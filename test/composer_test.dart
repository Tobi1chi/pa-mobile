// Everyday chat gestures: links, copying, pictures, drafts, several things
// waiting at once, and voice messages.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/media/voice_note.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/host_settings.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:pa_mobile/ui/app.dart';
import 'package:pa_mobile/ui/approval_sheet.dart';
import 'package:pa_mobile/ui/image_viewer.dart';
import 'package:pa_mobile/ui/links.dart';
import 'package:pa_mobile/ui/message_actions.dart';
import 'package:pa_mobile/ui/widgets/common.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

class _FakeRecorder implements VoiceNoteRecorder {
  _FakeRecorder(this.path);
  final String path;
  bool granted = true;
  Duration opening = Duration.zero;
  final log = <String>[];
  final _levels = StreamController<double>.broadcast();
  @override
  Stream<double> get levels => _levels.stream;
  @override
  Future<bool> hasPermission({required bool request}) async {
    log.add(request ? 'ask' : 'check');
    return granted || request;
  }

  @override
  Future<void> start() async {
    log.add('start');
    if (opening > Duration.zero) await Future<void>.delayed(opening);
  }

  @override
  Future<String?> stop() async {
    log.add('stop');
    return path;
  }

  @override
  Future<void> cancel() async => log.add('cancel');
  @override
  Future<void> dispose() async => log.add('dispose');
}

/// A host that answers the settings request; everything else is real.
class _SettingsHost extends PaController {
  _SettingsHost({required super.credentials, required super.openStore, required super.api, required super.notifier, super.connector});
  final changes = <Map<String, dynamic>>[];
  Object? failure;
  String model = 'a/flash';
  String? until;
  int cap = 5;
  int stops = 0;
  Map<String, Object> stopResult = {'stopped': true, 'workers': 0, 'background': 0, 'settled': true};
  Completer<void>? stopGate;
  Completer<void>? changeGate;

  @override
  bool get canStop => true;

  @override
  Future<Uint8List> mobileRequest(String path, {Uint8List? bytes}) async {
    if (failure != null) throw failure!;
    if (path == '/pa-app/mobile/stop') {
      expect(bytes, isNotNull);
      stops++;
      await stopGate?.future;
      return utf8.encode(jsonEncode(stopResult));
    }
    expect(path, '/pa-app/mobile/settings');
    if (bytes != null) {
      final change = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      changes.add(change);
      await changeGate?.future;
      model = change['model'] as String? ?? model;
      cap = change['dailyNotifyCap'] as int? ?? cap;
      if (change['quietMinutes'] case final int m) {
        until = m == 0 ? null : DateTime.now().add(Duration(minutes: m)).toUtc().toIso8601String();
      }
    }
    return utf8.encode(jsonEncode({
      'model': {
        'current': model,
        'options': [
          {'id': 'a/flash', 'name': 'Flash', 'provider': '甲'},
          {'id': 'a/pro', 'name': 'Pro', 'provider': '甲'},
          {'id': 'b/pro-max', 'name': 'Pro Max', 'provider': '乙'},
        ],
      },
      'quiet': {'enabled': false, 'start': '23:30', 'end': '07:30', 'until': until},
      'dailyNotifyCap': cap,
    }));
  }
}

class _Uploads extends HostApi {
  final sent = <(String, String?, int)>[];
  Object? failure;
  @override
  Future<String> uploadFile(Uri base, String token, List<int> bytes, {required String mime, String? name}) async {
    if (failure != null) throw failure!;
    sent.add((mime, name, bytes.length));
    return 'f${sent.length}';
  }
}

void main() {
  sqfliteFfiInit();

  group('links', () {
    String? linked(String text) {
      final nodes = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, inlineSyntaxes: [BareUrlSyntax()])
          .parseInline(text);
      return nodes.whereType<md.Element>().where((e) => e.tag == 'a').firstOrNull?.attributes['href'];
    }

    test('bare addresses stop before Chinese text and closing punctuation', () {
      expect(linked('看 https://a.example/x?y=1#z，然后回我'), 'https://a.example/x?y=1#z');
      expect(linked('https://a.example/路径'), 'https://a.example/');
      expect(linked('（https://a.example/x）。'), 'https://a.example/x');
      expect(linked('see https://a.example/x.'), 'https://a.example/x');
      expect(linked('see https://a.example/f_(math).'), 'https://a.example/f_(math)');
      expect(linked('(https://a.example/f_(math))'), 'https://a.example/f_(math)');
      expect(linked('(see https://a.example/x)'), 'https://a.example/x');
      expect(linked('https://a.example/f_(math)/y?z=1'), 'https://a.example/f_(math)/y?z=1');
      expect(linked('[原文](https://b.example/y)'), 'https://b.example/y');
      expect(linked('`https://a.example`'), isNull);
      expect(hasBareUrl('没有链接'), isFalse);
    });

    test('only web, mail and phone links leave the app', () {
      expect(openableLink('https://a.example'), isNotNull);
      expect(openableLink('mailto:someone@example.com'), isNotNull);
      for (final bad in ['javascript:alert(1)', 'file:///sdcard/x', 'intent://x#Intent;end', 'content://x', 'https://', '', null]) {
        expect(openableLink(bad), isNull, reason: '$bad');
      }
    });

    test('addresses of the host itself are told apart', () {
      expect(isHostOnlyLink(Uri.parse('http://127.0.0.1:6087/vnc.html?autoconnect=1')), isTrue);
      expect(isHostOnlyLink(Uri.parse('http://localhost:8080')), isTrue);
      expect(isHostOnlyLink(Uri.parse('https://a.example/127.0.0.1')), isFalse);
    });
  });

  test('only a double tilde strikes text out', () {
    String? struck(String text) {
      final nodes = md.Document(extensionSet: md.ExtensionSet.gitHubFlavored, inlineSyntaxes: [LiteralTildeSyntax()])
          .parseInline(text);
      expect(nodes.map((n) => n.textContent).join(), text.replaceAll('~~', ''));
      return nodes.whereType<md.Element>().where((e) => e.tag == 'del').firstOrNull?.textContent;
    }

    expect(struck('要 3~5 天，每天 2~3 次'), isNull);
    expect(struck('touch ~/pa-a and ~/pa-b'), isNull);
    expect(struck('~约 3 天~'), isNull);
    expect(struck('改成 ~~周四~~ 周五'), '周四');
    expect(struck('~~3~5 天~~ 一周'), '3~5 天');
    expect(copyableText('touch ~/pa-a，3~5 天'), 'touch ~/pa-a，3~5 天');
  });

  test('copied text reads like the bubble and keeps code and addresses', () {
    expect(copyableText('# 标题\n**重点** 看 [原文](https://a.example/a_b)'), '标题\n重点 看 原文 https://a.example/a_b');
    expect(copyableText('运行 `my_tool --x`：\n```sh\necho **raw** # keep\n```'), '运行 my_tool --x：\necho **raw** # keep');
  });

  test('approval summary names the recipient and skips the greeting', () {
    String? of(String body) => ParsedApproval(body).summary;
    expect(of('**致** someone@example.com\n**主题** 报名\n\n您好，\n\n补充公司和职位。'), '致 someone@example.com\n补充公司和职位。');
    expect(of('Dear Alex,\n\nThe form is attached.'), 'The form is attached.');
    expect(of('林工您好：\n周四可以。'), '周四可以。');
    expect(of('您好，请查收附件。'), '您好，请查收附件。');
    expect(of('您好，'), '您好，');
    expect(of(''), isNull);
  });

  test('approval summary shows the command, not the title again', () {
    const title = '允许本次操作使用 danger-full-access 权限：把文本 h…';
    const full = '允许本次操作使用 danger-full-access 权限：把文本 hi 写入 /tmp/demo.txt。';
    expect(ParsedApproval("$full\n\n**description**： demo\n\n**command**： printf 'hi' > /tmp/demo_a.txt\n\n工具：bash", title: title).summary,
        "printf 'hi' > /tmp/demo_a.txt");
    expect(ParsedApproval('$full\n\n工具：write', title: title).summary, '工具：write');
    expect(ParsedApproval('发出去？', title: '发出去？').summary, isNull);
    expect(ParsedApproval('发出去？周五前要。', title: '发出去？').summary, '发出去？周五前要。');
  });

  late Directory tmp;
  late _Uploads api;
  late FakeConnector connector;

  Future<_SettingsHost> open(WidgetTester tester, {bool online = true, Future<void> Function(PaController c)? seed}) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final creds = MemoryCredentialStore();
    await creds.save(Pairing(baseUrl: Uri.parse('https://host.example'), token: 't', device: testDevice));
    connector = FakeConnector()..failing = !online;
    final c = _SettingsHost(
      credentials: creds,
      openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/c.db'),
      api: api,
      notifier: NoopNotifier(),
      connector: connector.call,
    );
    await tester.runAsync(() async {
      await c.init();
      await seed?.call(c);
      if (online) {
        connector.last.host(welcome());
        while (!c.isOnline) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    });
    await tester.pumpWidget(PaApp(controller: c));
    await tester.pump(const Duration(milliseconds: 100));
    return c;
  }

  /// Real I/O (sqlite, files) finishes outside the fake clock.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> close(WidgetTester tester, PaController c) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      c.dispose();
      await c.store.close();
    });
  }

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('pa_composer');
    api = _Uploads();
  });
  tearDown(() async => tmp.delete(recursive: true));

  final now = DateTime.now().toUtc().toIso8601String();

  testWidgets('long press copies a message', (tester) async {
    final c = await open(tester, seed: (c) => c.storeSeqFrame(DeliverFrame(
        seq: 1, key: 'd1', text: '周五 **15:12** 有票', kind: DeliverKind.reply, tier: 1, at: now)));
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.longPress(find.textContaining('15:12', findRichText: true));
    await settle(tester);
    await tester.tap(find.text('复制'));
    await settle(tester);
    expect(copied, ['周五 15:12 有票']);
    await close(tester, c);
  });

  testWidgets('a sent picture opens full screen', (tester) async {
    final file = File('assets/images/cat.png').copySync('${tmp.path}/p.png');
    final c = await open(tester, seed: (c) => c.store.addOutgoing(
        const MessageFrame(clientId: 'p', text: '', attachments: [Attachment(id: 'f1', kind: 'image', mime: 'image/png')]),
        localPaths: {'f1': file.path}));
    await settle(tester); // decode
    await tester.tap(find.bySemanticsLabel('查看图片'));
    await settle(tester);
    expect(find.byType(ImageViewer), findsOneWidget);
    expect(find.bySemanticsLabel('保存图片'), findsNothing);
    await tester.tap(find.bySemanticsLabel('关闭'));
    await settle(tester);
    expect(find.byType(ImageViewer), findsNothing);
    await close(tester, c);
  });

  testWidgets('an unsent draft survives a restart and goes away once sent', (tester) async {
    var c = await open(tester);
    await tester.enterText(find.byType(TextField), '还没写完');
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    await close(tester, c);

    c = await open(tester);
    expect(find.text('还没写完'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('发送'));
    await settle(tester);
    expect(c.store.threadItems.last.outgoing.text, '还没写完');
    expect(c.store.meta('ui.draft'), isNull);
    await close(tester, c);
  });

  testWidgets('several waiting items: page through, answer the one on screen', (tester) async {
    ApprovalFrame ask(int seq, String title) => ApprovalFrame(
          seq: seq,
          key: 'a$seq',
          title: title,
          body: '正文',
          buttons: const [
            FrameButton(id: 'y', label: '同意', style: ButtonTone.primary),
            FrameButton(id: 'n', label: '不同意'),
          ],
          at: now,
        );
    final c = await open(tester, seed: (c) async {
      await c.storeSeqFrame(ask(1, '第一件'));
      await c.storeSeqFrame(ask(2, '第二件'));
    });
    expect(find.text('第一件'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    await tester.tap(find.text('1/2'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('第二件'), findsOneWidget);
    // Too soon after the swap: could be the rest of a double tap.
    await tester.tap(find.text('同意'));
    await settle(tester);
    expect(c.store.item('a2')!.chosenButton, isNull);
    await tester.tap(find.text('同意'));
    await settle(tester);
    expect(c.store.item('a2')!.chosenButton, 'y');
    expect(c.store.item('a1')!.chosenButton, isNull);
    // It stays until the host confirms, then the other one is back.
    expect(find.text('第二件'), findsOneWidget);
    connector.last.host(const ApprovalStateFrame(seq: 3, key: 'a2', state: ApprovalState.approved));
    await settle(tester);
    expect(find.text('第一件'), findsOneWidget);
    expect(find.text('1/2'), findsNothing);
    await tester.fling(find.text('第一件'), const Offset(-200, 0), 1000);
    await settle(tester);
    expect(find.text('第一件'), findsOneWidget);
    await close(tester, c);
  });

  testWidgets('a tap types and back returns to one line', (tester) async {
    final c = await open(tester);
    expect(find.text('点一下打字，按住说话'), findsOneWidget);
    final resting = tester.getSize(find.byType(PaComposerSurface)).height;
    await tester.tap(find.byType(TextField), warnIfMissed: false);
    await settle(tester);
    expect(tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus, isTrue);
    expect(find.textContaining('说点什么…'), findsOneWidget);
    expect(tester.getSize(find.byType(PaComposerSurface)).height, greaterThan(resting));

    // The keyboard closed by the system leaves an empty field at rest again.
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await tester.pump();
    tester.view.resetViewInsets();
    await settle(tester);
    expect(tester.getSize(find.byType(PaComposerSurface)).height, resting);

    await close(tester, c);
  });

  test('commands are told apart from messages', () {
    QuickInput? of(String s) => QuickInput.parse(s);
    expect(of('/')!.matches, QuickCommand.values);
    expect(of('、m')!.matches, [QuickCommand.model]);
    expect(of('／quiet 1h')!.arg, '1h');
    expect(of('/Model')!.command, QuickCommand.model);
    expect(of(' /model pro ')!.arg, 'pro');
    expect(of('/quiet 1h\n')!.arg, '1h');
    expect(of('/model')!.arg, isNull);
    expect(of('/model ')!.arg, '');
    expect(of('/modle flash')!.suggestion, QuickCommand.model);
    expect(of('/stpo')!.suggestion, isNull);
    expect(of('/stp 别发')!.suggestion, QuickCommand.stop);
    for (final message in ['/home/me 里有什么', '/tmp 里有什么', '/opt 里有什么', '/top 10', '、还有一件事', '1/2', '看 /model', '/quiet\n1h', '']) {
      expect(of(message), isNull, reason: message);
    }
  });

  test('choices follow what is typed and what already applies', () {
    final now = DateTime.utc(2026, 12, 25, 10);
    HostSettings at({bool daily = false, DateTime? until}) => HostSettings(
          model: 'a/flash',
          models: const [HostModel('a/flash', 'Flash', '甲')],
          quietDaily: daily,
          quietStart: '23:30',
          quietEnd: '07:30',
          quietUntil: until,
          dailyNotifyCap: 5,
        );
    Object? change(HostSettings s, QuickCommand c, String arg) {
      final o = matchOptions(c, s, now, arg);
      return o.length == 1 ? o.single.change : o.length;
    }

    expect(change(at(), QuickCommand.quiet, '1.5h'), {'quietMinutes': 90});
    expect(change(at(), QuickCommand.quiet, '45m'), {'quietMinutes': 45});
    expect(change(at(), QuickCommand.quiet, '25h'), 0);
    expect(change(at(), QuickCommand.quiet, 'off'), 0);
    expect(change(at(), QuickCommand.quiet, 'on'), {'quietDaily': true});
    expect(change(at(daily: true), QuickCommand.quiet, 'off'), {'quietDaily': false});
    // Ending a pause leaves the daily hours alone.
    expect(change(at(daily: true, until: now.add(const Duration(hours: 1))), QuickCommand.quiet, 'off'), {'quietMinutes': 0});
    expect(change(at(), QuickCommand.proactive, 'low'), {'dailyNotifyCap': 2});
    expect(at(until: now.subtract(const Duration(minutes: 1))).quietLabel(now), '关');
  });

  group('commands', () {
    TextEditingController field(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!;
    Future<void> type(WidgetTester tester, String text) async {
      if (field(tester).text.isEmpty) await tester.tap(find.byType(TextField), warnIfMissed: false);
      await tester.pump();
      await tester.enterText(find.byType(TextField), text);
      await settle(tester);
    }

    Future<void> send(WidgetTester tester) async {
      await tester.tap(find.bySemanticsLabel('发送'));
      await settle(tester);
    }

    Future<void> done(WidgetTester tester, PaController c) async {
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      await close(tester, c);
    }

    testWidgets('typing / lists them with current values, a tap changes one', (tester) async {
      final c = await open(tester);
      await type(tester, '、');
      expect(find.text('/model'), findsOneWidget);
      expect(find.text('Flash'), findsOneWidget);
      expect(find.text('/proactive'), findsOneWidget);
      await tester.tap(find.text('/model'));
      await settle(tester);
      expect(field(tester).text, '/model ');
      await tester.tap(find.text('Pro Max'));
      await settle(tester);
      expect(c.changes, [{'model': 'b/pro-max'}]);
      expect(find.text('已换成 Pro Max'), findsOneWidget);
      expect(field(tester).text, '');
      expect(c.threadItems, isEmpty);
      await done(tester, c);
    });

    testWidgets('text typed while a choice is being applied stays', (tester) async {
      final c = await open(tester);
      c.changeGate = Completer();
      await type(tester, '/model ');
      await tester.tap(find.text('Pro Max'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '/quiet 30m');
      await tester.pump();
      c.changeGate!.complete();
      await settle(tester);
      expect(c.changes, [{'model': 'b/pro-max'}]);
      expect(field(tester).text, '/quiet 30m');
      await done(tester, c);
    });

    testWidgets('text typed while /stop runs from the list stays', (tester) async {
      final c = await open(tester);
      c.stopGate = Completer();
      await type(tester, '/');
      await tester.tap(find.text('/stop'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '/model ');
      await tester.pump();
      c.stopGate!.complete();
      await settle(tester);
      expect(c.stops, 1);
      expect(field(tester).text, '/model ');
      await done(tester, c);
    });

    testWidgets('/stop acts at once and says what happened', (tester) async {
      final c = await open(tester);
      c.stopResult = {'stopped': true, 'workers': 2, 'background': 1, 'settled': true};
      await type(tester, '/stop 那封邮件');
      await send(tester);
      expect(c.stops, 0);
      expect(field(tester).text, '/stop 那封邮件');
      await type(tester, '/stop');
      await send(tester);
      expect(c.stops, 1);
      expect(find.text('停下了，派出去的 2 件也停了，还有 1 个后台命令在跑'), findsOneWidget);
      expect(field(tester).text, '');
      c.stopResult = {'stopped': false, 'workers': 0, 'background': 0, 'settled': true};
      await type(tester, '/');
      await tester.tap(find.text('/stop'));
      await settle(tester);
      expect(c.stops, 2);
      expect(find.text('她现在没在忙'), findsOneWidget);
      expect(field(tester).text, '');
      expect(c.threadItems, isEmpty);
      await done(tester, c);
    });

    testWidgets('a stop button stands next to the status only while she is busy', (tester) async {
      final c = await open(tester);
      final button = find.byKey(const ValueKey('stop'));
      expect(button, findsNothing);
      c.ephemeral(const StatusFrame(typing: true));
      await tester.pump(const Duration(milliseconds: 400));
      expect(button, findsOneWidget);
      expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
      c.stopGate = Completer();
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正在停下…'), findsOneWidget);
      expect(button, findsNothing);
      // A second request while the first is on its way does not reach the host.
      unawaited(c.stopWork());
      expect(c.stops, 1);
      c.stopGate!.complete();
      await settle(tester);
      expect(find.text('停下了'), findsOneWidget);
      expect(find.text('在线'), findsOneWidget);
      c.ephemeral(const StatusFrame(typing: true));
      c.failure = const HostApiException(0);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(button);
      await settle(tester);
      expect(find.text('连不上她，没能叫停'), findsOneWidget);
      expect(button, findsOneWidget);
      c.ephemeral(const StatusFrame());
      await done(tester, c);
    });

    testWidgets('a full command applies on send, an unclear one stays', (tester) async {
      final c = await open(tester);
      await type(tester, '/quiet 1h');
      await send(tester);
      expect(c.changes, [{'quietMinutes': 60}]);
      expect(find.textContaining('急事仍会找你'), findsOneWidget);
      await type(tester, '/model a/');
      await send(tester);
      expect(c.changes, hasLength(1));
      expect(field(tester).text, '/model a/');
      await type(tester, '/modle');
      await send(tester);
      expect(find.text('没有 /modle，是不是 /model？'), findsOneWidget);
      expect(field(tester).text, '/modle');
      expect(c.threadItems, isEmpty);
      await done(tester, c);
    });

    testWidgets('an old or unreachable host is said plainly and nothing is lost', (tester) async {
      final c = await open(tester);
      c.failure = const HostApiException(404);
      await type(tester, '/proactive low');
      expect(find.text('电脑上的 PA 更新后才能在这里改'), findsOneWidget);
      c.failure = const HostApiException(0);
      await send(tester);
      expect(find.text('连不上她，设置改不了'), findsOneWidget);
      expect(field(tester).text, '/proactive low');
      expect(c.threadItems, isEmpty);
      await done(tester, c);
    });

    testWidgets('a path is an ordinary message', (tester) async {
      final c = await open(tester);
      await type(tester, '/tmp 里有什么');
      expect(find.text('/model'), findsNothing);
      await send(tester);
      expect(c.threadItems, hasLength(1));
      expect(c.changes, isEmpty);
      await done(tester, c);
    });

    testWidgets('the + sheet opens the same choices and keeps the draft', (tester) async {
      final c = await open(tester);
      await type(tester, '写到一半');
      await tester.tap(find.bySemanticsLabel('更多'));
      await settle(tester);
      expect(find.text('提醒我'), findsNothing);
      await tester.tap(find.text('快捷设置'));
      await settle(tester);
      await tester.tap(find.text('/proactive'));
      await settle(tester);
      await tester.tap(find.text('多'));
      await settle(tester);
      expect(c.changes, [{'dailyNotifyCap': 10}]);
      expect(find.text('/proactive'), findsNothing);
      expect(field(tester).text, '写到一半');
      await done(tester, c);
    });
  });

  group('hold to talk', () {
    late _FakeRecorder recorder;
    setUp(() {
      recorder = _FakeRecorder('${tmp.path}/v.m4a');
      File(recorder.path).writeAsBytesSync(List.filled(64, 1));
      final real = VoiceNoteRecorder.create;
      VoiceNoteRecorder.create = () => recorder;
      addTearDown(() => VoiceNoteRecorder.create = real);
    });

    Future<TestGesture> hold(WidgetTester tester, Duration time) async {
      final g = await tester.startGesture(tester.getCenter(find.byType(TextField)));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(time);
      return g;
    }

    testWidgets('release sends the recording with its length', (tester) async {
      final c = await open(tester);
      final g = await hold(tester, const Duration(seconds: 3));
      expect(find.text('松开发送 · 上滑取消'), findsOneWidget);
      await g.up();
      await settle(tester);
      expect(recorder.log, ['check', 'start', 'stop', 'dispose']);
      expect(api.sent, [('audio/mp4', '语音3秒.m4a', 64)]);
      expect(c.store.threadItems.last.outgoing.attachments.single.kind, 'voice');
      expect(find.text('语音 3″'), findsOneWidget);
      await close(tester, c);
    });

    testWidgets('sliding up, or a very short press, sends nothing', (tester) async {
      final c = await open(tester);
      var g = await hold(tester, const Duration(seconds: 2));
      await g.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(find.text('松开取消'), findsOneWidget);
      await g.up();
      await settle(tester);
      g = await hold(tester, const Duration(milliseconds: 200));
      await g.up();
      await settle(tester);
      expect(recorder.log.where((l) => l == 'cancel'), hasLength(2));
      expect(recorder.log, isNot(contains('stop')));
      expect(api.sent, isEmpty);
      expect(find.byType(TextField), findsOneWidget);
      await close(tester, c);
    });

    testWidgets('the first press only asks for the microphone', (tester) async {
      recorder.granted = false;
      final c = await open(tester);
      final g = await hold(tester, const Duration(seconds: 2));
      await g.up();
      await settle(tester);
      expect(recorder.log, ['check', 'ask', 'dispose']);
      expect(find.text('可以录音了，按住说话'), findsOneWidget);
      await close(tester, c);
    });

    testWidgets('a recording that cannot be sent stays in the composer', (tester) async {
      final c = await open(tester);
      api.failure = const SocketException('down');
      final g = await hold(tester, const Duration(seconds: 2));
      await g.up();
      await settle(tester);
      expect(find.text('语音2秒.m4a'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      await settle(tester);
      expect(jsonDecode(c.store.meta('ui.draft')!)['files'], hasLength(1));
      await close(tester, c);
    });

    testWidgets('a slow microphone shows that it is opening and only counts live time', (tester) async {
      recorder.opening = const Duration(seconds: 2);
      final c = await open(tester);
      var g = await hold(tester, const Duration(seconds: 1));
      expect(find.text('正在打开麦克风…'), findsOneWidget);
      await g.up(); // gave up before it opened
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(recorder.log, ['check', 'start', 'cancel', 'dispose']);
      expect(find.byType(TextField), findsOneWidget);
      recorder.log.clear();
      g = await hold(tester, const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 4));
      await g.up();
      await settle(tester);
      expect(recorder.log, ['check', 'start', 'stop', 'dispose']);
      expect(api.sent.single.$2, '语音4秒.m4a');
      await close(tester, c);
    });

    testWidgets('while typing, or over a draft, holding is left to the text field', (tester) async {
      final c = await open(tester);
      await tester.tap(find.byType(TextField), warnIfMissed: false);
      await settle(tester);
      var g = await hold(tester, const Duration(seconds: 2));
      await g.up();
      await settle(tester);
      await tester.enterText(find.byType(TextField), '草稿');
      tester.widget<TextField>(find.byType(TextField)).focusNode!.unfocus();
      await settle(tester);
      g = await hold(tester, const Duration(seconds: 2));
      await g.up();
      await settle(tester);
      expect(recorder.log, isEmpty);
      await tester.pump(const Duration(milliseconds: 600));
      await settle(tester);
      await close(tester, c);
    });

    testWidgets('the placeholder stops explaining after three voice messages', (tester) async {
      final c = await open(tester);
      for (var i = 0; i < 3; i++) {
        expect(find.text('点一下打字，按住说话'), findsOneWidget);
        final g = await hold(tester, const Duration(seconds: 2));
        await g.up();
        // Sending goes through real files and sqlite, slower on a busy machine.
        for (var n = 0; n < 20 && c.store.meta('ui.voiceNotes') != '${i + 1}'; n++) {
          await settle(tester);
        }
        await settle(tester);
      }
      expect(find.textContaining('说点什么…'), findsOneWidget);
      await close(tester, c);
    });

    testWidgets('losing the connection does not drop the finger', (tester) async {
      final c = await open(tester);
      final g = await hold(tester, const Duration(seconds: 1));
      connector.failing = true;
      connector.last.hostClose(1006);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('松开发送 · 上滑取消'), findsOneWidget);
      await g.up();
      await settle(tester);
      expect(recorder.log, contains('stop'));
      await close(tester, c);
    });
  });
}
