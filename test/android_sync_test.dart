import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/net/connection.dart';
import 'package:pa_mobile/net/host_api.dart';
import 'package:pa_mobile/notify/android_sync.dart';
import 'package:pa_mobile/notify/notifier.dart';
import 'package:pa_mobile/notify/tier_policy.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/state/credentials.dart';
import 'package:pa_mobile/state/pa_controller.dart';
import 'package:pa_mobile/store/thread_store.dart';
import 'package:pa_mobile/ui/app.dart';
import 'package:pa_mobile/ui/meet_screen.dart';
import 'package:pa_mobile/ui/theme.dart';
import 'package:pa_mobile/ui/widgets/common.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fakes.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  const channel = MethodChannel('dev.paopen.pa_mobile/sync');

  test(
    'paired cold sync publishes connection state and stops on unpair',
    () async {
      final states = <(String?, String)>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        if (call.method == 'connection') {
          states.add((
            call.arguments['host'] as String?,
            call.arguments['phase'] as String,
          ));
        }
        return null;
      });
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      final controller = await openController(androidSync: AndroidSync());
      addTearDown(() => closeController(controller));
      expect(controller.foreground, isFalse);
      controller.stateChanged(const ConnSnapshot(phase: ConnPhase.online));
      controller.stateChanged(
        const ConnSnapshot(
          phase: ConnPhase.online,
          rtt: Duration(milliseconds: 10),
        ),
      );
      controller.stateChanged(const ConnSnapshot(phase: ConnPhase.waiting));
      await controller.unpair();
      expect(
        states.where((state) => state == ('host.example', 'online')),
        hasLength(1),
      );
      expect(states, contains(('host.example', 'waiting')));
      expect(states.last.$1, isNull);
    },
  );

  testWidgets('the first meeting follows the full-screen call permission', (
    tester,
  ) async {
    const settings = MethodChannel('dev.paopen.pa_mobile/settings');
    bool? allowed = false;
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    messenger.setMockMethodCallHandler(
      settings,
      (call) async => call.method == 'fullScreenAllowed' ? allowed : null,
    );
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(settings, null);
    });
    final controller = (await tester.runAsync(
      () => openController(androidSync: AndroidSync()),
    ))!;
    final row = find.widgetWithText(PaRow, '让我能打给你');
    Finder inRow(String text) =>
        find.descendant(of: row, matching: find.text(text));
    Future<void> comeBack() async {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
    }

    await tester.pumpWidget(
      PaScope(
        controller: controller,
        child: MaterialApp(theme: buildTheme(), home: const MeetScreen()),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(inRow('允许'), findsOneWidget);

    // Allowed in the system page, then back to the app.
    allowed = true;
    await comeBack();
    expect(inRow('已允许'), findsOneWidget);
    expect(inRow('允许'), findsNothing);

    // Withdrawn again.
    allowed = false;
    await comeBack();
    expect(inRow('允许'), findsOneWidget);

    // Before Android 14 there is no switch, installing already allows it.
    allowed = null;
    await comeBack();
    expect(inRow('已允许'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => closeController(controller));
  });

  test(
    'approval replay rings once and repeated actions wait for the host',
    () async {
      final notifier = NoopNotifier();
      final controller = await openController(notifier: notifier);
      addTearDown(() => closeController(controller));
      controller.foreground = false;
      final now = DateTime.now();
      final pending = approval(
        1,
        'a',
        now,
        now.add(const Duration(minutes: 1)),
      );
      final expired = approval(
        2,
        'b',
        now,
        now.subtract(const Duration(minutes: 1)),
      );
      await controller.storeSeqFrame(pending);
      await controller.storeSeqFrame(pending);
      await controller.storeSeqFrame(expired);
      expect(notifier.shown.map((entry) => (entry.$1.id, entry.$2)), [
        ('a', NotifyForm.ring),
      ]);
      await Future.wait([
        controller.pressButton('a', 'yes'),
        controller.pressButton('a', 'yes'),
        controller.pressButton('b', 'yes'),
      ]);
      final action = controller.store.outbox.single as ActionFrame;
      expect((action.key, action.buttonId), ('a', 'yes'));
      expect(controller.store.item('a')?.isPendingApproval, isTrue);
      await controller.accepted(AcceptedFrame(clientId: action.clientId));
      await controller.pressButton('a', 'yes');
      expect(controller.store.outbox, isEmpty);
    },
  );
}

ApprovalFrame approval(int seq, String key, DateTime at, DateTime expiry) =>
    ApprovalFrame(
      seq: seq,
      key: key,
      title: 'test',
      body: 'test',
      buttons: const [FrameButton(id: 'yes', label: '同意')],
      at: at.toIso8601String(),
      expiresAt: expiry.toIso8601String(),
    );

Future<PaController> openController({
  AndroidSync? androidSync,
  Notifier? notifier,
}) async {
  final credentials = MemoryCredentialStore();
  await credentials.save(
    Pairing(
      baseUrl: Uri.parse('https://host.example'),
      token: 'test',
      device: const DeviceInfo(
        id: 'device',
        name: 'device',
        platform: 'android',
      ),
    ),
  );
  final controller = PaController(
    credentials: credentials,
    openStore: () => ThreadStore.open(databaseFactoryFfi, inMemoryDatabasePath),
    api: HostApi(),
    notifier: notifier ?? NoopNotifier(),
    androidSync: androidSync,
    connector: (_) async => FakeWs(),
  );
  await controller.init();
  return controller;
}

Future<void> closeController(PaController controller) async {
  await controller.unpair();
  controller.dispose();
  await controller.store.close();
}
