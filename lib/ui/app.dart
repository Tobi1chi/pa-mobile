import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../state/pa_controller.dart';
import '../store/thread_store.dart';
import 'approval_sheet.dart';
import 'android_design.dart';
import 'android_voice_call.dart';
import 'call_screen.dart';
import 'pair_screen.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'thread_screen.dart';

class PaScope extends InheritedNotifier<PaController> {
  const PaScope({super.key, required PaController controller, this.openVoiceCall, required super.child}) : super(notifier: controller);

  final ValueChanged<Uri>? openVoiceCall;

  static PaController of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<PaScope>()!.notifier!;
  static PaController read(BuildContext context) => context.getInheritedWidgetOfExactType<PaScope>()!.notifier!;

  static void showVoiceCall(BuildContext context, Uri address) =>
      context.getInheritedWidgetOfExactType<PaScope>()!.openVoiceCall?.call(address);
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
  Uri? _voiceAddress;
  bool _voiceMinimized = false;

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
    if (p != _phase && p == AppPhase.unpaired) {
      _nav.currentState?.popUntil((r) => r.isFirst);
      if (_voiceAddress != null) setState(() => _voiceAddress = null);
    }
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
        if (Platform.isAndroid) {
          await _nav.currentState!.push(MaterialPageRoute<void>(
            builder: (_) => AndroidDesignScreen(panel: 'Approval', itemKey: e.key),
          ));
        } else {
          await showApprovalSheet(ctx, e.key);
        }
      case OpenCall():
        if (_openCallKey == e.key) return;
        _openCallKey = e.key;
        await _nav.currentState!.push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => Platform.isAndroid
              ? AndroidDesignScreen(
                  panel: _callPanel(c, e.key),
                  itemKey: e.key,
                )
              : CallScreen(itemKey: e.key),
        ));
        _openCallKey = null;
      case ShowShare():
        c.takePendingShare();
        if (c.phase != AppPhase.paired) return;
        _nav.currentState!.popUntil((r) => r.isFirst);
        if (Platform.isAndroid) {
          await _nav.currentState!.push(MaterialPageRoute<void>(
            builder: (_) => AndroidDesignScreen(panel: 'Share', share: e.payload, externalShare: e.external),
          ));
        } else {
          await showShareSheet(ctx, e.payload, external: e.external);
        }
    }
  }

  String _callPanel(PaController controller, String key) {
    final item = controller.store.item(key);
    if (item == null || item.type != ItemType.deliver) return 'Urgent';
    final call = item.deliver;
    return call.callExpiresAt == null || call.callTone == 'urgent' ? 'Urgent' : 'MissYou';
  }

  @override
  Widget build(BuildContext context) {
    return PaScope(
      controller: widget.controller,
      openVoiceCall: (address) => setState(() {
        _voiceAddress = address;
        _voiceMinimized = false;
      }),
      child: MaterialApp(
        title: 'PA',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        navigatorKey: _nav,
        scaffoldMessengerKey: _messenger,
        builder: (context, child) {
          final address = _voiceAddress;
          return Stack(fit: StackFit.expand, children: [
            child!,
            if (address != null) ...[
              Offstage(
                offstage: _voiceMinimized,
                child: AndroidVoiceCall(
                  key: ValueKey(address),
                  address: address,
                  agent: widget.controller.agentName,
                  onMinimize: () => setState(() => _voiceMinimized = true),
                  onEnd: () => setState(() => _voiceAddress = null),
                ),
              ),
              if (_voiceMinimized)
                Positioned(
                  top: MediaQuery.paddingOf(context).top + 8,
                  left: 0,
                  right: 0,
                  child: Center(child: FilledButton(
                    onPressed: () => setState(() => _voiceMinimized = false),
                    child: const Text('返回通话'),
                  )),
                ),
            ],
          ]);
        },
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
      AppPhase.unpaired => Platform.isAndroid ? const AndroidDesignScreen(key: ValueKey('pair'), panel: 'Pair') : const PairScreen(),
      AppPhase.paired => Platform.isAndroid ? const AndroidDesignScreen(key: ValueKey('home'), panel: 'Home') : const ThreadScreen(),
    };
  }
}
