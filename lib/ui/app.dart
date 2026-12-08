import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../state/pa_controller.dart';
import 'approval_sheet.dart';
import 'call_screen.dart';
import 'pair_screen.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'thread_screen.dart';

class PaScope extends InheritedNotifier<PaController> {
  const PaScope({super.key, required PaController controller, required super.child}) : super(notifier: controller);

  static PaController of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PaScope>()!.notifier!;
  static PaController read(BuildContext context) => context.getInheritedWidgetOfExactType<PaScope>()!.notifier!;
}

class PaApp extends StatefulWidget {
  const PaApp({super.key, required this.controller});
  final PaController controller;

  @override
  State<PaApp> createState() => _PaAppState();
}

class _PaAppState extends State<PaApp> {
  final _nav = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<UiEvent>? _sub;
  String? _openCallKey;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.events.listen(_onEvent);
    widget.controller.addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      widget.controller.flushPending();
      final share = widget.controller.takePendingShare();
      if (share != null && widget.controller.phase == AppPhase.paired) _onEvent(share);
    });
  }

  AppPhase? _phase;

  /// Back on the pairing screen (4401 or unpaired): drop any open pages.
  void _onChange() {
    final p = widget.controller.phase;
    if (p != _phase && p == AppPhase.unpaired) _nav.currentState?.popUntil((r) => r.isFirst);
    _phase = p;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _onEvent(UiEvent e) async {
    final ctx = _nav.currentContext;
    if (ctx == null) return;
    final c = widget.controller;
    switch (e) {
      case Toast():
        _messenger.currentState?.showSnackBar(SnackBar(content: Text(e.message)));
      case OpenApproval():
        _nav.currentState!.popUntil((r) => r.isFirst);
        await showApprovalSheet(ctx, e.key);
      case OpenCall():
        if (_openCallKey == e.key) return;
        _openCallKey = e.key;
        await _nav.currentState!.push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => CallScreen(itemKey: e.key),
        ));
        _openCallKey = null;
      case ShowShare():
        c.takePendingShare();
        if (c.phase != AppPhase.paired) return;
        _nav.currentState!.popUntil((r) => r.isFirst);
        await showShareSheet(ctx, e.payload, external: e.external);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PaScope(
      controller: widget.controller,
      child: MaterialApp(
        title: 'PA',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        navigatorKey: _nav,
        scaffoldMessengerKey: _messenger,
        home: const _Root(),
      ),
    );
  }
}

class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    return switch (c.phase) {
      AppPhase.loading => const Scaffold(body: SizedBox.shrink()),
      AppPhase.unpaired => const PairScreen(),
      AppPhase.paired => const ThreadScreen(),
    };
  }
}
