import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'net/host_api.dart';
import 'notify/android_sync.dart';
import 'notify/notifier.dart';
import 'share/share_channel.dart';
import 'state/credentials.dart';
import 'state/pa_controller.dart';
import 'state/native_runtime.dart';
import 'store/thread_store.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final androidSync = Platform.isAndroid ? AndroidSync() : null;
  const useNative = bool.fromEnvironment('PA_NATIVE_RUNTIME', defaultValue: true);
  final runtime = Platform.isAndroid || Platform.isIOS ? NativeRuntime() : null;
  // Stop a previously installed native owner before the Dart driver opens the DB.
  if (!useNative) await runtime?.handoff();
  final controller = PaController(
    credentials: SecureCredentialStore(),
    native: useNative ? runtime : null,
    openStore: () async => ThreadStore.open(databaseFactory, '${await getDatabasesPath()}/pa_thread.db'),
    api: HostApi(),
    notifier: LocalNotifier(androidSync: androidSync),
    androidSync: androidSync,
    share: ShareChannel(),
    supportDir: getApplicationSupportDirectory,
    platform: Platform.isIOS ? 'ios' : 'android',
  );
  runApp(PaApp(controller: controller));
  await controller.init();
}
