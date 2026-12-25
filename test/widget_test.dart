// Smoke tests for the main screens with synthetic data.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/protocol/pair_uri.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:pa_mobile/ui/widgets/hero.dart';
import 'package:pa_mobile/ui/app.dart';
import 'package:pa_mobile/ui/approval_sheet.dart';
import 'package:pa_mobile/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

/// Home keeps ambient animations running, so pumpAndSettle never settles.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  sqfliteFfiInit();

  Future<(PaController, Directory)> pairedController(WidgetTester tester, {bool online = false, bool remote = false}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pa_w')))!;
    final creds = MemoryCredentialStore();
    await creds.save(Pairing(
      baseUrl: Uri.parse('https://host.example'),
      token: 't',
      device: testDevice,
      remote: remote ? const RemoteEndpoint(publicKey: 'test') : null,
    ));
    final connector = FakeConnector()..failing = !online;
    final c = PaController(
      credentials: creds,
      openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/w.db'),
      api: HostApi(),
      notifier: NoopNotifier(),
      connector: connector.call,
    );
    await tester.runAsync(() async {
      await c.init();
      await c.store.setMeta('agent.name', '测试助手');
      final now = DateTime.now().toUtc().toIso8601String();
      await c.storeSeqFrame(DeliverFrame(
          seq: 1, key: 'b1', text: '早。有两件事：\n\n1. **一件**\n2. 另一件', kind: DeliverKind.briefing, tier: 1, at: now));
      await c.storeSeqFrame(ApprovalFrame(
        seq: 2,
        key: 'a1',
        title: '发出这封邮件？',
        body: '**致** someone@example.com\n\n正文',
        buttons: const [
          FrameButton(id: 'x.allow', label: '同意', style: ButtonTone.primary),
          FrameButton(id: 'x.reject', label: '不同意'),
          FrameButton(id: 'x.revise', label: '要改'),
        ],
        at: now,
      ));
      await c.storeSeqFrame(DeliverFrame(
        seq: 3,
        key: 'n1',
        text: '高铁查到了',
        kind: DeliverKind.notice,
        tier: 2,
        at: now,
        buttons: const [FrameButton(id: 'buy', label: '买吧')],
      ));
      await c.storeSeqFrame(DeliverFrame(seq: 4, key: 'n1#2', text: '续：还有 23 张', kind: DeliverKind.notice, tier: 2, at: now));
      await c.sendMessage('票先别买');
      if (online) {
        connector.last.host(welcome());
        while (!c.isOnline) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    });
    return (c, tmp);
  }

  testWidgets('thread shows her messages, the pinned approval and the offline state', (tester) async {
    final (c, tmp) = await pairedController(tester);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.bySemanticsLabel(RegExp('^测试助手')), findsWidgets);
    expect(find.textContaining('早。有两件事', findRichText: true), findsOneWidget);
    expect(find.text('发出这封邮件？'), findsOneWidget);
    // Offline: the pinned card can't be answered here.
    expect(find.text('同意'), findsNothing);
    expect(find.text('重连后可处理'), findsOneWidget);
    // Split message: chips only once, under the last part.
    expect(find.text('买吧'), findsOneWidget);
    expect(find.text('票先别买'), findsOneWidget);
    expect(find.text('待发送'), findsOneWidget);
    expect(find.textContaining('手机找不到她'), findsOneWidget);

    await tester.runAsync(() async {
      c.dispose();
      await tmp.delete(recursive: true);
    });
  });

  testWidgets('online: pinned approval with inline buttons and the full sheet', (tester) async {
    final (c, tmp) = await pairedController(tester, online: true);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('手机找不到她'), findsNothing);
    final pinned = find.byType(HeroCard);
    expect(PaTokens.of(tester.element(pinned.first)).isDark, isTrue);
    // Inline: the primary button and one other; the third is in the sheet.
    expect(find.text('同意'), findsOneWidget);
    expect(find.text('不同意'), findsOneWidget);
    expect(find.text('要改'), findsNothing);

    // Approval sheet shows the full body and all buttons.
    await tester.tap(find.text('看全文 ›'));
    await settle(tester);
    expect(find.descendant(of: find.byType(ApprovalSheet), matching: find.textContaining('someone@example.com', findRichText: true)),
        findsOneWidget);
    expect(find.text('要改'), findsOneWidget);

    await tester.runAsync(() async {
      c.dispose();
      await c.store.close();
      await tmp.delete(recursive: true);
    });
  });

  testWidgets('menu sheet disables screens without a protocol', (tester) async {
    final (c, tmp) = await pairedController(tester);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.bySemanticsLabel(RegExp('看板、事件和设置')));
    await settle(tester);
    expect(find.text('她做了什么'), findsOneWidget);
    expect(find.text('要用 PA Remote 配对'), findsNWidgets(2));
    await tester.tap(find.text('设置'));
    await settle(tester);
    await tester.tap(find.text('连接与配对'));
    await settle(tester);
    expect(find.textContaining('https://host.example'), findsNothing);
    await tester.tap(find.text('点一下显示完整地址'));
    await settle(tester);
    final fullAddress = find.textContaining('https://host.example');
    expect(fullAddress, findsOneWidget);
    expect(tester.widget<Text>(fullAddress).maxLines, isNull);
    expect(tester.widget<Text>(fullAddress).overflow, isNot(TextOverflow.ellipsis));
    await tester.tap(fullAddress);
    await settle(tester);
    expect(fullAddress, findsNothing);
    await tester.tap(find.bySemanticsLabel('返回'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel('返回'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('看板、事件和设置')));
    await settle(tester);
    await tester.tap(find.text('通知与来电'));
    await settle(tester);
    expect(find.text('急事来电'), findsOneWidget);
    await tester.runAsync(() async {
      c.dispose();
      await tmp.delete(recursive: true);
    });
  });

  testWidgets('native dashboard reads the paired snapshot offline and settings change the theme', (tester) async {
    final (c, tmp) = await pairedController(tester, remote: true);
    await tester.runAsync(() => c.store.setMeta('host.dashboard', jsonEncode({
      'at': '2026-12-10T00:00:00.000Z',
      'cards': [{'id': 'card-1', 'goal': '主机同步事项', 'waiting': '', 'status': '已确认'}],
    })));
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.bySemanticsLabel(RegExp('看板、事件和设置')));
    await settle(tester);
    await tester.tap(find.text('看板'));
    await settle(tester);
    expect(find.text('主机同步事项'), findsOneWidget);
    expect(find.textContaining('电脑暂时连不上'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('返回'));
    await settle(tester);
    await tester.tap(find.bySemanticsLabel(RegExp('看板、事件和设置')));
    await settle(tester);
    await tester.ensureVisible(find.text('设置'));
    await tester.tap(find.text('设置'));
    await settle(tester);
    await tester.tap(find.text('外观'));
    await settle(tester);
    expect(find.text('跟随系统'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('莓粉')), findsWidgets);
    await tester.runAsync(() async {
      c.dispose();
      await tmp.delete(recursive: true);
    });
  });
}
