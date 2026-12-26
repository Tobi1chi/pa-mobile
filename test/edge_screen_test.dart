import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pa_mobile/state/edge_sync.dart';
import 'package:pa_mobile/ui/edge_screen.dart';

void main() {
  const channel = MethodChannel('dev.paopen.pa_mobile/edge');

  Future<void> open(WidgetTester tester, Map<String, Object?> status) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'status' ? {'bound': true, 'enabled': true, 'pending': 0, ...status} : null,
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
    final edge = EdgeSync((_) async => {});
    addTearDown(edge.dispose);
    await tester.pumpWidget(MaterialApp(home: EdgeScreen(edge)));
    await tester.pumpAndSettle();
  }

  testWidgets('says when access is granted but the system has not connected the listener', (tester) async {
    await open(tester, {'notificationsWaiting': true, 'lastError': 'listener_unavailable'});
    expect(find.textContaining('系统还没有接通'), findsOneWidget);
    expect(find.text('listener_unavailable'), findsNothing);
  });

  testWidgets('drops the stale listener error once connected and keeps other errors', (tester) async {
    await open(tester, {'notificationsWaiting': false, 'lastError': 'listener_unavailable'});
    expect(find.textContaining('系统还没有接通'), findsNothing);
    expect(find.text('listener_unavailable'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await open(tester, {'notificationsWaiting': false, 'lastError': 'operation_failed'});
    expect(find.text('operation_failed'), findsOneWidget);
  });
}
