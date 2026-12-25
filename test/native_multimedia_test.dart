// Tests for Route B pure-native Flutter UI, PaTokens Light/Dark themes,
// PaSelector rebuild isolation, BrowserTakeoverScreen (GT-04), and
// NativeCallScreen + ActiveCallPill lifecycle.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/media/browser_media.dart';
import 'package:pa_mobile/media/call_media.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:pa_mobile/ui/app.dart';
import 'package:pa_mobile/ui/browser_takeover_screen.dart';
import 'package:pa_mobile/ui/native_call_screen.dart';
import 'package:pa_mobile/ui/pa_selectors.dart';
import 'package:pa_mobile/ui/theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

void main() {
  sqfliteFfiInit();

  group('PaTokens Light/Dark themes', () {
    test('provides distinct light & dark palettes across all 5 accents without invert hacks', () {
      for (var i = 0; i < 5; i++) {
        final light = buildTheme(brightness: Brightness.light, accentIndex: i).extension<PaTokens>()!;
        final dark = buildTheme(brightness: Brightness.dark, accentIndex: i).extension<PaTokens>()!;
        expect(light.isDark, isFalse);
        expect(dark.isDark, isTrue);
        expect(light.bg, isNot(equals(dark.bg)));
        expect(light.card, isNot(equals(dark.card)));
        expect(light.ink, isNot(equals(dark.ink)));
      }
    });
  });

  group('BrowserSessionController GT-04 invariants', () {
    test('blocks pointer/text/SMS writes until lease granted, and revokes on disconnect', () async {
      final port = DemoBrowserMediaPort(stepBoundaryDelay: Duration.zero);
      final ctrl = BrowserSessionController(port);
      await ctrl.connect();
      expect(ctrl.mode, BrowserControlMode.watching);
      expect(ctrl.canWrite, isFalse);

      // Read-only mode must discard writes & SMS codes.
      expect(await ctrl.sendPointer(const BrowserPointerEvent(kind: BrowserPointerKind.tap, nx: 0.5, ny: 0.5)), isFalse);
      expect(await ctrl.sendText('secret'), isFalse);
      ctrl.setDetectedSmsCode('482910');
      expect(ctrl.pendingSmsCode, isNull);
      expect(port.recordedPointers, isEmpty);
      expect(port.recordedTexts, isEmpty);

      // Request takeover -> lease granted -> writes & SMS injection succeed.
      await ctrl.requestTakeover();
      expect(ctrl.mode, BrowserControlMode.takenOver);
      expect(ctrl.canWrite, isTrue);
      ctrl.setDetectedSmsCode('482910');
      expect(ctrl.pendingSmsCode, '482910');
      expect(await ctrl.sendPointer(const BrowserPointerEvent(kind: BrowserPointerKind.tap, nx: 0.25, ny: 0.75)), isTrue);
      expect(await ctrl.injectPendingSmsCode(), isTrue);
      expect(ctrl.pendingSmsCode, isNull);
      expect(port.recordedPointers.length, 1);
      expect(port.recordedTexts, ['482910']);

      // Disconnect immediately revokes lease & clears staged OTP.
      ctrl.setDetectedSmsCode('999111');
      expect(ctrl.pendingSmsCode, '999111');
      port.simulateDisconnect();
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.mode, BrowserControlMode.disconnected);
      expect(ctrl.canWrite, isFalse);
      expect(ctrl.pendingSmsCode, isNull);
      expect(await ctrl.sendText('should-drop'), isFalse);
      expect(port.recordedTexts, ['482910']);

      ctrl.dispose();
    });
  });

  group('BrowserTakeoverScreen native UI', () {
    testWidgets('shows the failure reason when the host declines takeover', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: BrowserTakeoverScreen(port: _DeclinedBrowserMediaPort()),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('我来'));
      await tester.pumpAndSettle();
      expect(find.text('浏览器仍处于接管中，请稍后重试'), findsOneWidget);
      expect(find.text('她在操作'), findsWidgets);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('ignores an SMS consent result that arrives after hand-back', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final port = DemoBrowserMediaPort(stepBoundaryDelay: Duration.zero);
      final consent = Completer<String?>();
      final methods = <String>[];
      const channel = MethodChannel('dev.paopen.pa_mobile/sms');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
        methods.add(call.method);
        return call.method == 'start' ? consent.future : Future.value(null);
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: BrowserTakeoverScreen(port: port, enableSmsConsent: true),
      ));
      await tester.pumpAndSettle();
      expect(find.text('读取短信验证码'), findsNothing);
      await tester.tap(find.text('我来'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('读取短信验证码'));
      await tester.tap(find.text('读取短信验证码'));
      await tester.pumpAndSettle();
      expect(find.text('正在等待短信…'), findsOneWidget);
      await tester.tap(find.text('好了，交还给她'));
      await tester.pumpAndSettle();
      consent.complete('482910');
      await tester.pumpAndSettle();
      expect(methods, ['start', 'cancel']);
      expect(find.text('482910'), findsNothing);
      expect(port.recordedTexts, isEmpty);
    });

    testWidgets('transitions read-only -> takeover -> send text -> hand back in one tree', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      final port = DemoBrowserMediaPort(stepBoundaryDelay: Duration.zero);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: BrowserTakeoverScreen(port: port),
      ));
      await tester.pumpAndSettle();

      // Starts read-only with window tabs and steps visible.
      expect(find.text('12306 改签'), findsWidgets);
      expect(find.text('她在操作'), findsWidgets);
      expect(find.text('我来'), findsOneWidget);
      expect(find.text('打字发到网页里'), findsNothing);

      // Tap "我来" -> enters takeover mode with text bar & hand-back button.
      await tester.tap(find.text('我来'));
      await tester.pumpAndSettle();
      expect(find.text('你在操作'), findsOneWidget);
      expect(find.text('好了，交还给她'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '123456');
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('发到网页'));
      await tester.pumpAndSettle();
      expect(port.recordedTexts, ['123456']);
      await tester.tap(find.text('删一个字'));
      await tester.tap(find.text('回车'));
      expect(port.recordedKeys, [BrowserKey.backspace, BrowserKey.enter]);

      // Dragging up over the picture scrolls the page down by the same share.
      final surface = find.byType(InteractiveViewer);
      await tester.drag(surface, const Offset(0, -60));
      await tester.pumpAndSettle();
      final scrolls = port.recordedPointers.where((e) => e.kind == BrowserPointerKind.scroll);
      expect(scrolls, isNotEmpty);
      expect(scrolls.fold<double>(0, (sum, e) => sum + e.deltaY), greaterThan(.1));
      expect(port.recordedPointers.where((e) => e.kind == BrowserPointerKind.tap), isEmpty);

      // Hand back -> returns to read-only.
      await tester.tap(find.text('好了，交还给她'));
      await tester.pumpAndSettle();
      expect(find.text('她在操作'), findsWidgets);
      expect(find.text('我来'), findsOneWidget);
    });
  });

  group('NativeCallScreen & floating minimize pill', () {
    testWidgets('supports voice/video toggle, text input, minimize without drop, and hangup', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pa_call')))!;
      final creds = MemoryCredentialStore();
      await creds.save(Pairing(baseUrl: Uri.parse('https://host.example'), token: 't', device: testDevice));
      final connector = FakeConnector();
      final c = PaController(
        credentials: creds,
        openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/c.db'),
        api: HostApi(),
        notifier: NoopNotifier(),
        connector: connector.call,
      );
      await tester.runAsync(() async {
        await c.init();
        await c.store.setMeta('agent.name', '猫猫');
        connector.last.host(welcome());
        while (!c.isOnline) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      });

      final callPort = DemoCallMediaPort(connectDelay: Duration.zero);
      await tester.pumpWidget(PaApp(
        controller: c,
        callPortFactory: () => callPort,
      ));
      await tester.pump(const Duration(milliseconds: 80));

      // Start call from ThreadScreen header button.
      await tester.tap(find.bySemanticsLabel('和她通话'));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(NativeCallScreen), findsOneWidget);
      expect(find.text('我在听，直接说就行，随时可以打断我。'), findsOneWidget);

      // Typing with the keyboard up keeps what she says in view.
      await tester.tap(find.bySemanticsLabel('改成打字'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 330 * 3);
      await tester.pump(const Duration(milliseconds: 80));
      final caption = tester.getRect(find.text('我在听，直接说就行，随时可以打断我。'));
      expect(caption.bottom, lessThanOrEqualTo(tester.getRect(find.text('打字跟她说…')).top));
      tester.view.resetViewInsets();
      await tester.tap(find.bySemanticsLabel('改成打字'));
      await tester.pump(const Duration(milliseconds: 80));

      // Toggle video mode in the same screen.
      await tester.tap(find.bySemanticsLabel('开启视频'));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('远端视频轨已就绪'), findsOneWidget);

      // Minimize to floating pill without dropping session.
      await tester.tap(find.bySemanticsLabel('收起到后台'));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(ActiveCallPill), findsOneWidget);

      // Restore and hang up.
      await tester.tap(find.byType(ActiveCallPill));
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(ActiveCallPill), findsNothing);
      await tester.tap(find.bySemanticsLabel('挂断'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(NativeCallScreen), findsNothing);

      await tester.runAsync(() async {
        c.dispose();
        await c.store.close();
        await tmp.delete(recursive: true);
      });
    });
  });

  group('PaSelector rebuild isolation', () {
    testWidgets('typing / status changes do not rebuild unrelated selector slices', (tester) async {
      final tmp = (await tester.runAsync(() => Directory.systemTemp.createTemp('pa_sel')))!;
      final creds = MemoryCredentialStore();
      await creds.save(Pairing(baseUrl: Uri.parse('https://host.example'), token: 't', device: testDevice));
      final connector = FakeConnector();
      final c = PaController(
        credentials: creds,
        openStore: () => ThreadStore.open(databaseFactoryFfi, '${tmp.path}/s.db'),
        api: HostApi(),
        notifier: NoopNotifier(),
        connector: connector.call,
      );
      await tester.runAsync(() => c.init());

      var threadSliceBuilds = 0;
      var headerSliceBuilds = 0;

      await tester.pumpWidget(PaScope(
        controller: c,
        child: MaterialApp(
          home: Column(
            children: [
              PaSelector<int>(
                selector: (ctrl) => ctrl.threadItems.length,
                builder: (_, count, _) {
                  threadSliceBuilds++;
                  return Text('items:$count');
                },
              ),
              PaSelector<bool>(
                selector: (ctrl) => ctrl.typing,
                builder: (_, typing, _) {
                  headerSliceBuilds++;
                  return Text('typing:$typing');
                },
              ),
            ],
          ),
        ),
      ));
      expect(threadSliceBuilds, 1);
      expect(headerSliceBuilds, 1);

      c.ephemeral(const StatusFrame(typing: true));
      await tester.pump();
      expect(headerSliceBuilds, 2);
      expect(threadSliceBuilds, 1); // Thread slice untouched!

      await tester.runAsync(() async {
        c.dispose();
        await tmp.delete(recursive: true);
      });
    });
  });
}

class _DeclinedBrowserMediaPort extends DemoBrowserMediaPort {
  bool _declined = false;

  @override
  BrowserMediaSnapshot get current => _declined
      ? super.current.copyWith(error: '浏览器仍处于接管中，请稍后重试')
      : super.current;

  @override
  Future<BrowserLease?> requestTakeover(String taskId) async {
    _declined = true;
    return null;
  }
}
