import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

ApprovalFrame approval(int seq, String key, {String title = '发出邮件？'}) => ApprovalFrame(
      seq: seq,
      key: key,
      title: title,
      body: '正文',
      buttons: const [FrameButton(id: 'p.allow', label: '同意', style: ButtonTone.primary)],
      at: DateTime.now().toUtc().toIso8601String(),
    );

void main() {
  sqfliteFfiInit();
  late Directory dir;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pa_store_test');
    path = '${dir.path}/t.db';
  });
  tearDown(() => dir.delete(recursive: true));

  Future<ThreadStore> open() => ThreadStore.open(databaseFactoryFfi, path);

  test('writes frames, raises lastSeq, survives reopen', () async {
    final s = await open();
    expect(s.lastSeq, 0);
    final r = await s.applySeqFrame(deliver(1, 'k1', text: '一'));
    expect(r.isNew, isTrue);
    await s.applySeqFrame(deliver(2, 'k2', text: '二'));
    expect(s.lastSeq, 2);
    await s.close();

    final s2 = await open();
    expect(s2.lastSeq, 2);
    expect(s2.threadItems.map((i) => i.deliver.text), ['一', '二']);
    await s2.close();
  });

  test('dedupes by key: same key updates in place, keeps position and choice', () async {
    final s = await open();
    await s.applySeqFrame(deliver(1, 'k1', text: 'old'));
    await s.applySeqFrame(deliver(2, 'k2'));
    await s.addAction(const ActionFrame(clientId: 'c1', key: 'k1', buttonId: 'b'));
    final r = await s.applySeqFrame(deliver(3, 'k1', text: 'new'));
    expect(r.isNew, isFalse);
    expect(s.threadItems, hasLength(2));
    expect(s.threadItems.first.deliver.text, 'new');
    expect(s.threadItems.first.chosenButton, 'b');
    expect(s.lastSeq, 3);
    // a replay of an old seq doesn't lower lastSeq
    await s.applySeqFrame(deliver(1, 'k1', text: 'new'));
    expect(s.lastSeq, 3);
    await s.close();
  });

  test('split messages key, key#2 stay separate and ordered', () async {
    final s = await open();
    await s.applySeqFrame(deliver(1, 'long', text: 'part 1'));
    await s.applySeqFrame(deliver(2, 'long#2', text: 'part 2'));
    expect(s.threadItems.map((i) => i.id), ['long', 'long#2']);
    await s.close();
  });

  test('approvals are pinned until approval-state, then leave a trace at the end', () async {
    final s = await open();
    await s.applySeqFrame(approval(1, 'a1'));
    await s.applySeqFrame(deliver(2, 'k2'));
    expect(s.pendingApprovals.single.id, 'a1');
    expect(s.threadItems.map((i) => i.id), ['k2']);

    await s.applySeqFrame(const ApprovalStateFrame(seq: 3, key: 'a1', state: ApprovalState.approved));
    expect(s.pendingApprovals, isEmpty);
    expect(s.threadItems.map((i) => i.id), ['k2', 'a1']);
    expect(s.item('a1')!.approvalState, ApprovalState.approved);

    // A late duplicate of the approval doesn't pin it again.
    await s.applySeqFrame(approval(1, 'a1'));
    expect(s.pendingApprovals, isEmpty);
    await s.close();
  });

  test('approval-state for an unknown key keeps a stub that blocks later pins', () async {
    final s = await open();
    await s.applySeqFrame(const ApprovalStateFrame(seq: 1, key: 'ghost', state: ApprovalState.expired));
    expect(s.threadItems, isEmpty, reason: 'stub has nothing to show');
    await s.applySeqFrame(approval(2, 'ghost'));
    expect(s.pendingApprovals, isEmpty);
    await s.close();
  });

  test('manual dismiss unpins; a real state still lands', () async {
    final s = await open();
    await s.applySeqFrame(approval(1, 'a1'));
    await s.dismissApproval('a1');
    expect(s.pendingApprovals, isEmpty);
    expect(s.item('a1')!.dismissed, isTrue);
    await s.close();
    final s2 = await open();
    expect(s2.pendingApprovals, isEmpty);
    await s2.applySeqFrame(const ApprovalStateFrame(seq: 2, key: 'a1', state: ApprovalState.handledElsewhere));
    expect(s2.item('a1')!.approvalState, ApprovalState.handledElsewhere);
    await s2.close();
  });

  test('outbox persists until accepted', () async {
    final s = await open();
    final item = await s.addOutgoing(const MessageFrame(clientId: 'c1', text: '你好'), localPaths: {'f1': '/tmp/x.png'});
    await s.addAction(const ActionFrame(clientId: 'c2', key: 'k', buttonId: 'b'));
    expect(item.accepted, isFalse);
    expect(item.localPaths, {'f1': '/tmp/x.png'});
    await s.close();

    final s2 = await open();
    expect(s2.outbox.map((f) => f.clientId), ['c1', 'c2']);
    expect(s2.threadItems.single.outgoing.text, '你好');
    expect(await s2.markAccepted('c1'), isTrue);
    expect(await s2.markAccepted('c1'), isFalse, reason: 'second accepted is a no-op');
    expect(s2.outbox.map((f) => f.clientId), ['c2']);
    expect(s2.threadItems.single.accepted, isTrue);
    await s2.close();

    final s3 = await open();
    expect(s3.outbox.map((f) => f.clientId), ['c2']);
    expect(s3.threadItems.single.accepted, isTrue);
    await s3.close();
  });

  test('host log reset lowers lastSeq; clear wipes everything', () async {
    final s = await open();
    await s.applySeqFrame(deliver(9, 'k'));
    await s.resetLastSeq(3);
    expect(s.lastSeq, 3);
    await s.setMeta('agent.name', '测试助手');
    await s.clear();
    expect(s.lastSeq, 0);
    expect(s.items, isEmpty);
    expect(s.meta('agent.name'), isNull);
    await s.close();
  });
}
