// Renders the redesigned screens to PNG for side-by-side checks against the
// 「按旅程重画」 artboards. Skipped unless PA_SHOTS points at an output folder:
//
//   PA_SHOTS=/tmp/shots PA_CJK_FONT_DIR=/path/to/ttf flutter test test/screens_test.dart
//
// PA_CJK_FONT_DIR may hold PingFang-400/500/600.ttf (or any CJK TTF) so the
// Chinese text renders instead of tofu boxes.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/protocol/pair_uri.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:pa_mobile/media/browser_media.dart';
import 'package:pa_mobile/media/call_media.dart';
import 'package:pa_mobile/ui/browser_takeover_screen.dart';
import 'package:pa_mobile/ui/app.dart';
import 'package:pa_mobile/ui/call_screen.dart';
import 'package:pa_mobile/ui/memory_screen.dart';
import 'package:pa_mobile/ui/share_sheet.dart';
import 'package:pa_mobile/share/share_channel.dart';
import 'package:pa_mobile/ui/dashboard_screen.dart';
import 'package:pa_mobile/ui/menu_sheet.dart';
import 'package:pa_mobile/ui/personal_settings_screen.dart';
import 'package:pa_mobile/ui/settings_screen.dart';
import 'package:pa_mobile/ui/thread_screen.dart';
import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

final _out = Platform.environment['PA_SHOTS'];

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File(f);
      if (!file.existsSync()) continue;
      loader.addFont(Future.value(ByteData.sublistView(await file.readAsBytes())));
    }
    await loader.load();
  }

  await load('Inter', ['assets/fonts/Inter-400.ttf', 'assets/fonts/Inter-500.ttf', 'assets/fonts/Inter-600.ttf']);
  final cjk = Platform.environment['PA_CJK_FONT_DIR'];
  if (cjk != null) {
    final files = Directory(cjk).listSync().whereType<File>().map((f) => f.path).where((p) => p.endsWith('.ttf')).toList()
      ..sort();
    await load('PingFang SC', files);
  }
}

void main() {
  sqfliteFfiInit();
  setUpAll(() async {
    if (_out != null) {
      Directory(_out!).createSync(recursive: true);
      await _loadFonts();
    }
  });

  Future<(PaController, Directory, FakeConnector)> controller(
    WidgetTester tester, {
    bool online = true,
    bool remote = true,
    Future<void> Function(PaController c)? seed,
  }) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pa_shots')))!;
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
      openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/s.db'),
      api: HostApi(),
      notifier: NoopNotifier(),
      connector: connector.call,
    );
    await tester.runAsync(() async {
      await c.init();
      await c.store.setMeta('agent.name', '猫猫');
      await seed?.call(c);
      if (online && !remote) {
        connector.last.host(welcome());
        while (!c.isOnline) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    });
    return (c, tmp, connector);
  }

  Future<void> shot(WidgetTester tester, String name) async {
    debugDisableShadows = false;
    addTearDown(() => debugDisableShadows = true);
    for (final v in tester.binding.renderViews) {
      v.markNeedsPaint();
    }
    await tester.pump(const Duration(milliseconds: 100));
    // Let real image decodes (avatar asset / files) finish.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await tester.pump(const Duration(milliseconds: 600));
    await expectLater(find.byType(PaApp), matchesGoldenFile('$_out/$name.png'));
  }

  Future<void> done(WidgetTester tester, PaController c, Directory tmp) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      await tmp.delete(recursive: true);
    });
  }

  String ago(Duration d) => DateTime.now().subtract(d).toUtc().toIso8601String();
  String ahead(Duration d) => DateTime.now().add(d).toUtc().toIso8601String();

  Future<void> homeSeed(PaController c) async {
    await c.storeSeqFrame(DeliverFrame(
        seq: 1, key: 'y1', text: '好，晚安。我夜里接着查。', kind: DeliverKind.reply, tier: 1, at: ago(const Duration(hours: 10))));
    await c.storeSeqFrame(DeliverFrame(
      seq: 2,
      key: 'b1',
      text: '早。有两件事：\n1. Luma 的回信写好了，**等你点头**\n2. 周五 **15:12** 二等座还有 23 张，要现在买吗？',
      kind: DeliverKind.briefing,
      tier: 1,
      at: ago(const Duration(minutes: 2)),
      buttons: const [FrameButton(id: 'wait', label: '票先别买，开完会再说'), FrameButton(id: 'buy', label: '买吧')],
    ));
    await c.storeSeqFrame(ApprovalFrame(
      seq: 3,
      key: 'a1',
      title: '回 Luma 的报名邮件',
      body: '**致** events@luma.example\n**主题** Re: AAIF Beijing Meetup\n\n补公司和职位，草稿写好了\n\n您好，\n\n感谢审核。补充报名信息如下：\n公司：[你的公司]\n职位：[你的职位]\n\n> Luma 凌晨来信要你补公司和职位，我按你的资料填好了。 https://mail.example/1',
      buttons: const [
        FrameButton(id: 'x.allow', label: '同意', style: ButtonTone.primary),
        FrameButton(id: 'x.reject', label: '不同意'),
      ],
      expiresAt: ahead(const Duration(minutes: 28, seconds: 30)),
      at: ago(const Duration(minutes: 2)),
    ));
  }

  testWidgets('home', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: homeSeed);
    await tester.pumpWidget(PaApp(controller: c));
    await shot(tester, '01_home');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('offline', (tester) async {
    final (c, tmp, _) = await controller(tester, online: false, remote: false, seed: (c) async {
      await homeSeed(c);
      await c.sendMessage('票先别买，开完会再说');
    });
    await tester.pumpWidget(PaApp(controller: c));
    await shot(tester, '13_offline');
    await done(tester, c, tmp);
  }, skip: _out == null);

  String todayAt(int h, int m) {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day, h, m).toUtc().toIso8601String();
  }

  Future<void> dashSeed(PaController c) async {
    await homeSeed(c);
    await c.store.setMeta('pair.since', ago(const Duration(days: 45)));
    await c.store.setMeta('ui.met', '1');
    await c.store.setMeta('host.dashboard', jsonEncode({
      'at': ago(const Duration(minutes: 1)),
      'cards': [
        {'id': 'c1', 'goal': 'AAIF 北京 Meetup 报名', 'status': '', 'next': '', 'waiting': '回信写好了，等你点头', 'updatedAt': ago(const Duration(minutes: 3))},
        {'id': 'c2', 'goal': '周五去杭州', 'status': '盯余票', 'next': '15:12 那班还有 23 张，你说开完会再定', 'waiting': '', 'updatedAt': ago(const Duration(minutes: 30))},
        {'id': 'c3', 'goal': '和林工过清单', 'status': '她准备了议程草稿，会前一小时发你', 'next': '', 'waiting': '', 'updatedAt': ago(const Duration(hours: 2))},
        {'id': 'c4', 'goal': '续订域名', 'status': '续好了', 'next': '', 'waiting': '', 'updatedAt': ago(const Duration(days: 1)), 'closedAt': ago(const Duration(days: 1))},
      ],
      'activity': [
        {'id': 'a1', 'at': DateTime.parse(todayAt(16, 20)).millisecondsSinceEpoch, 'title': '挡掉一个推销电话', 'source': 'phone'},
        {'id': 'a2', 'at': DateTime.parse(todayAt(14, 5)).millisecondsSinceEpoch, 'title': '归档了房东的月度账单邮件', 'source': 'mail'},
        {'id': 'a3', 'at': DateTime.parse(todayAt(11, 30)).millisecondsSinceEpoch, 'title': '把飞书里林工约的会同步进日历', 'source': 'calendar', 'cardId': 'c3'},
        {'id': 'a4', 'at': DateTime.parse(todayAt(9, 12)).millisecondsSinceEpoch, 'title': '归档 11 封订阅和通知邮件', 'source': 'mail'},
        {'id': 'a5', 'at': DateTime.parse(todayAt(3, 40)).millisecondsSinceEpoch, 'title': '夜里整理了昨天的记忆', 'source': 'memory'},
      ],
      'sources': [
        {'id': 'mail', 'label': '邮件', 'status': 'ok', 'recent': [
          {'id': 'e1', 'at': todayAt(1, 14), 'kind': 'mail', 'title': 'Luma：请补充公司和职位', 'tier': 3, 'handling': '等你'},
          {'id': 'e2', 'at': todayAt(14, 5), 'kind': 'mail', 'title': '房东：12 月账单', 'tier': 0, 'handling': '归档'},
        ]},
        {'id': 'calendar', 'label': '飞书', 'status': 'ok', 'recent': [
          {'id': 'e3', 'at': todayAt(11, 30), 'kind': 'calendar', 'title': '林工约周四 14:00 过清单', 'tier': 1},
        ]},
        {'id': 'phone', 'label': '电话', 'status': 'ok', 'recent': [
          {'id': 'e4', 'at': todayAt(16, 20), 'kind': 'call', 'title': '陌生来电 · 疑似推销', 'tier': 0, 'handling': '挡掉'},
        ]},
      ],
      'browser': null,
    }));
  }

  Future<void> page(WidgetTester tester, PaController c, Widget page) async {
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 50));
    final ctx = tester.element(find.byType(ThreadScreen));
    Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => page));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('menu', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: dashSeed);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 50));
    showMenuSheet(tester.element(find.byType(ThreadScreen)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, '09_menu');
    await done(tester, c, tmp);
  }, skip: _out == null);

  final pages = <String, Widget Function()>{
    '17_set_home': () => const SettingsHomeScreen(),
    '11_notify': () => const NotifySettingsScreen(),
    '18_look': () => const AppearanceScreen(),
    '19_sound': () => const SoundScreen(),
    '20_ext': () => const ExtensionsScreen(),
    '10_log': () => const DashboardScreen(DashboardPage.activity),
    '14_board': () => const DashboardScreen(DashboardPage.board),
    '15_events': () => const DashboardScreen(DashboardPage.events),
    '12_device': () => const DeviceScreen(),
  };
  for (final e in pages.entries) {
    testWidgets(e.key, (tester) async {
      final (c, tmp, _) = await controller(tester, remote: false, seed: dashSeed);
      await page(tester, c, e.value());
      await shot(tester, e.key);
      await done(tester, c, tmp);
    }, skip: _out == null);
  }

  testWidgets('03_urgent', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: (c) async {
      await c.storeSeqFrame(DeliverFrame(
        seq: 1,
        key: 'u1',
        text: '航班取消了\n要你马上选一班\nCA1234 北京→杭州 · 今晚 19:40 已取消',
        kind: DeliverKind.notice,
        tier: 4,
        at: ago(const Duration(seconds: 5)),
        buttons: const [FrameButton(id: 'a', label: '21:05\n今晚 · 剩 4 座'), FrameButton(id: 'b', label: '7:30\n明早 · 充足')],
      ));
    });
    await page(tester, c, const CallScreen(itemKey: 'u1'));
    await shot(tester, '03_urgent');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('04_missyou', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: (c) async {
      await c.storeSeqFrame(DeliverFrame(
        seq: 1,
        key: 'g1',
        text: '想听听你今天怎么样',
        kind: DeliverKind.notice,
        tier: 3,
        at: ago(const Duration(seconds: 5)),
        callExpiresAt: ahead(const Duration(minutes: 1)),
        callTone: 'gentle',
        opener: '在干嘛呢',
        questions: const ['今天累不累？', '晚饭吃了没？'],
      ));
    });
    await page(tester, c, const CallScreen(itemKey: 'g1'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await shot(tester, '04_missyou');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('06_call', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false);
    final port = DemoCallMediaPort(connectDelay: Duration.zero);
    await tester.pumpWidget(PaApp(controller: c, callPortFactory: () => port));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.bySemanticsLabel('和她通话'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await shot(tester, '06_call');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('05_meet', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: (c) async {
      await c.store.setMeta('pair.since', DateTime.now().toUtc().toIso8601String());
    });
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(seconds: 2));
    await shot(tester, '05_meet');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('13_pair', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pa_shots')))!;
    final c = PaController(
      credentials: MemoryCredentialStore(),
      openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/s.db'),
      api: HostApi(),
      notifier: NoopNotifier(),
      connector: FakeConnector().call,
    );
    await tester.runAsync(c.init);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, '13_pair');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('08_share', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: homeSeed);
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 50));
    unawaited(showShareSheet(
      tester.element(find.byType(ThreadScreen)),
      const SharePayload(subject: '杭州周末两日游：西溪湿地与龙井村路线', text: 'https://travel.example.com/hz'),
      external: false,
    ));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('稍后提醒'));
    await tester.pump(const Duration(milliseconds: 400));
    await shot(tester, '08_share');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('21_memory', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: (c) async {
      await dashSeed(c);
      final night = DateTime.now().subtract(const Duration(days: 1));
      await c.store.setMeta('memory.summary', jsonEncode({
        'count': 312,
        'categories': {'人': 46, '偏好': 88, '在跟的事': 23, '习惯': 61, '其他': 94},
        'batches': [
          {'id': 'b1', 'date': '${night.year}-${'${night.month}'.padLeft(2, '0')}-${'${night.day}'.padLeft(2, '0')}', 'added': 3, 'corrected': 1},
        ],
      }));
    });
    await page(tester, c, const MemoryScreen());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump(const Duration(milliseconds: 300));
    await shot(tester, '21_memory');
    await done(tester, c, tmp);
  }, skip: _out == null);

  testWidgets('24_web', (tester) async {
    final (c, tmp, _) = await controller(tester, remote: false, seed: dashSeed);
    await page(tester, c, BrowserTakeoverScreen(port: DemoBrowserMediaPort(stepBoundaryDelay: Duration.zero)));
    await tester.pump(const Duration(milliseconds: 500));
    await shot(tester, '24_webwatch');
    await tester.tap(find.text('我来'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await shot(tester, '25_webyou');
    await done(tester, c, tmp);
  }, skip: _out == null);
}
