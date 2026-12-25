import 'dart:async';

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import '../media/browser_media.dart';
import '../media/call_media.dart';
import '../media/native_call_port.dart';
import '../media/pa_remote_browser_port.dart';
import '../state/credentials.dart';
import '../state/pa_controller.dart';
import 'approval_sheet.dart';
import 'browser_takeover_screen.dart';
import 'call_screen.dart';
import 'native_call_screen.dart';
import 'pa_selectors.dart';
import 'meet_screen.dart';
import 'pair_screen.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'thread_screen.dart';
import 'widgets/common.dart';

typedef BrowserPortFactory = BrowserMediaPort Function();
typedef CallPortFactory = CallMediaPort Function();

class PaScope extends InheritedNotifier<PaController> {
  const PaScope({
    super.key,
    required PaController controller,
    this.onStartNativeCall,
    this.onOpenBrowserTakeover,
    required super.child,
  }) : super(notifier: controller);

  final void Function({String? callKey, bool withVideo})? onStartNativeCall;
  final void Function({String? taskId})? onOpenBrowserTakeover;

  static PaController of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PaScope>()!.notifier!;
  static PaController read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PaScope>()!.notifier!;

  static void startNativeCall(BuildContext context, {String? callKey, bool withVideo = false}) =>
      context.getInheritedWidgetOfExactType<PaScope>()!.onStartNativeCall?.call(
            callKey: callKey,
            withVideo: withVideo,
          );

  static void openBrowserTakeover(BuildContext context, {String? taskId}) =>
      context.getInheritedWidgetOfExactType<PaScope>()!.onOpenBrowserTakeover?.call(taskId: taskId);
}

/// Unified pure-native Flutter app shell (Android + iOS) following Route B
/// (GT-10 / GT-11): zero WebView artboard shell, true Light/Dark PaTokens, and
/// decoupled native multimedia sessions.
class PaApp extends StatefulWidget {
  const PaApp({
    super.key,
    required this.controller,
    this.browserPortFactory,
    this.callPortFactory,
  });

  final PaController controller;
  final BrowserPortFactory? browserPortFactory;
  final CallPortFactory? callPortFactory;

  @override
  State<PaApp> createState() => _PaAppState();
}

class _PaAppState extends State<PaApp> {
  final _nav = GlobalKey<NavigatorState>();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<UiEvent>? _sub;
  String? _openCallKey;
  GlobalKey? _callNotice;
  CallSessionController? _activeCall;
  bool _callMinimized = false;
  NativeCalls? _calls;

  @override
  void initState() {
    super.initState();
    _sub = widget.controller.events.listen(_onEvent);
    widget.controller.addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _onChange();
      widget.controller.flushPending();
      _openPendingShare();
    });
  }

  AppPhase? _phase;
  Pairing? _pairing;

  /// A new pairing may replace another without visiting the pairing screen.
  void _onChange() {
    final p = widget.controller.phase;
    final pairing = widget.controller.pairing;
    if (p == _phase && identical(_pairing, pairing)) return;
    final leavingPairing = _phase == AppPhase.paired;
    _phase = p;
    _pairing = pairing;
    if (leavingPairing || p == AppPhase.unpaired) {
      _nav.currentState?.popUntil((r) => r.isFirst);
      unawaited(_activeCall?.hangup());
      _teardownCall();
      _calls?.detach();
      _calls = null;
    }
    if (p == AppPhase.paired && pairing != null) {
      if (widget.controller.nativeActive && widget.callPortFactory == null) {
        final calls = _calls = NativeCalls();
        calls.events.listen((view) {
          if (!mounted || _activeCall != null || _calls != calls || view['phase'] == 'ended') return;
          _showCall(NativeCallPort(calls, widget.controller.callTicket, restored: view));
        });
        unawaited(calls.attach());
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openPendingShare();
      });
    }
  }

  void _openPendingShare() {
    final controller = widget.controller;
    if (controller.phase != AppPhase.paired) return;
    final share = controller.takePendingShare();
    if (share != null) unawaited(_onEvent(share));
  }

  void _teardownCall() {
    final call = _activeCall;
    if (call == null) return;
    call.removeListener(_onActiveCallChanged);
    setState(() {
      _activeCall = null;
      _callMinimized = false;
    });
    scheduleMicrotask(call.dispose);
  }

  void _onActiveCallChanged() {
    if (!mounted) return;
    final snapshot = _activeCall?.snapshot;
    if (snapshot?.phase == CallPhase.ended) {
      final notice = snapshot?.notice;
      _teardownCall();
      if (notice != null) {
        _callNotice = GlobalKey();
        _messenger.currentState?.showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 92),
          content: Text(notice, key: _callNotice),
        ));
      }
    }
  }

  CallMediaPort? _createCallPort() {
    if (widget.callPortFactory != null) return widget.callPortFactory!();
    if (_calls case final calls?) return NativeCallPort(calls, widget.controller.callTicket);

    return null;
  }

  BrowserMediaPort? _createBrowserPort() {
    if (widget.browserPortFactory != null) return widget.browserPortFactory!();
    final p = widget.controller.pairing;
    if (p?.remote != null) {
      return PaRemoteBrowserMediaPort(
        tunnelProvider: widget.controller.ensureRemoteTunnel,
        deviceId: p!.device.id,
        authToken: p.token,
      );
    }
    return null;
  }

  void _startNativeCall({String? callKey, bool withVideo = false}) {
    if (_activeCall != null) {
      _minimize(false);
      return;
    }
    final port = _createCallPort();
    if (port == null) {
      _showMessage('通话需要通过 PA Remote 配对');
      return;
    }
    unawaited(_showCall(port).start(callKey: callKey, withVideo: withVideo));
  }

  void _minimize(bool value) {
    _activeCall?.showLevels(!value);
    setState(() => _callMinimized = value);
  }

  CallSessionController _showCall(CallMediaPort port) {
    if (_callNotice?.currentContext != null) _messenger.currentState?.removeCurrentSnackBar();
    _callNotice = null;
    final session = CallSessionController(
      port,
      agentName: widget.controller.agentName,
      avatarPath: widget.controller.avatarPath,
    );
    session.addListener(_onActiveCallChanged);
    setState(() {
      _activeCall = session;
      _callMinimized = false;
    });
    return session;
  }

  void _openBrowserTakeover({String? taskId}) {
    final port = _createBrowserPort();
    if (port == null) {
      _showMessage('观看浏览器需要通过 PA Remote 配对');
      return;
    }
    _nav.currentState?.push(MaterialPageRoute<void>(
      builder: (_) => BrowserTakeoverScreen(
        port: port,
        initialTaskId: taskId,
        enableSmsConsent: widget.controller.androidSync != null,
      ),
    ));
  }

  void _showMessage(String message) {
    if (_messenger.currentState case final messenger?) showHint(messenger, message);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChange);
    _sub?.cancel();
    _activeCall?.removeListener(_onActiveCallChanged);
    _activeCall?.dispose();
    _calls?.detach();
    super.dispose();
  }

  Future<void> _onEvent(UiEvent e) async {
    final c = widget.controller;
    if (e is ActivityDetached) {
      _nav.currentState?.popUntil((route) => route.isFirst);
      // The native service retains the peer. Close only the local preview.
      if (_activeCall?.snapshot.videoEnabled == true) unawaited(_activeCall?.toggleVideo());
      return;
    }
    final ctx = _nav.currentContext;
    if (ctx == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _nav.currentContext != null) unawaited(_onEvent(e));
      });
      return;
    }
    switch (e) {
      case Toast():
        _showMessage(e.message);
      case OpenApproval():
        _nav.currentState!.popUntil((r) => r.isFirst);
        await showApprovalSheet(ctx, e.key);
      case OpenCall():
        if (_openCallKey == e.key) return;
        _openCallKey = e.key;
        final incoming = _nav.currentState!.push(PageRouteBuilder<void>(
          fullscreenDialog: true,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => CallScreen(itemKey: e.key),
        ));
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _openCallKey == e.key) unawaited(c.androidSync?.revealCallWindow());
        });
        await incoming;
        await c.androidSync?.clearCallWindow();
        _openCallKey = null;
      case ShowShare():
        if (c.phase != AppPhase.paired) return;
        c.takePendingShare();
        _nav.currentState!.popUntil((r) => r.isFirst);
        await showShareSheet(ctx, e.payload, external: e.external);
      case ActivityDetached():
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return PaScope(
      controller: widget.controller,
      onStartNativeCall: _startNativeCall,
      onOpenBrowserTakeover: _openBrowserTakeover,
      child: PaSelector<PaAppearance>(
        selector: PaAppearance.from,
        builder: (context, appearance, _) => MaterialApp(
          title: 'PA',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(brightness: Brightness.light, accentIndex: appearance.accentIndex, skin: appearance.pack?.light),
          darkTheme: buildTheme(brightness: Brightness.dark, accentIndex: appearance.accentIndex, skin: appearance.pack?.dark),
          themeMode: appearance.themeMode,
          navigatorKey: _nav,
          scaffoldMessengerKey: _messenger,
          builder: (context, child) {
            final call = _activeCall;
            final pages = Stack(
              fit: StackFit.expand,
              children: [
                child!,
                if (call != null) ...[
                  Offstage(
                    offstage: _callMinimized,
                    child: NativeCallScreen(
                      key: ValueKey(call),
                      session: call,
                      onMinimize: () => _minimize(true),
                      onEnded: _teardownCall,
                    ),
                  ),
                  if (_callMinimized)
                    Positioned(
                      top: MediaQuery.paddingOf(context).top + 8,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: ActiveCallPill(
                          session: call,
                          onRestore: () => _minimize(false),
                          onHangup: () => unawaited(call.hangup()),
                        ),
                      ),
                    ),
                ],
              ],
            );
            // Full-screen pages (camera, pictures, calls) switch the status bar
            // to light icons. This is what it returns to.
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: Theme.of(context).brightness == Brightness.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
              child: pages,
            );
          },
          home: const _Root(),
        ),
      ),
    );
  }
}

class _Root extends StatelessWidget {
  const _Root();

  @override
  Widget build(BuildContext context) {
    // The first-meeting page shows once after a fresh pairing ('pair.since'
    // is only written by a pairing made on this build).
    return PaSelector<(AppPhase, bool)>(
      selector: (c) => (
        c.phase,
        c.phase == AppPhase.paired && c.store.meta(metMetaKey) == null && c.store.meta('pair.since') != null,
      ),
      builder: (_, s, _) => switch (s) {
        (AppPhase.loading, _) => const Scaffold(body: SizedBox.shrink()),
        (AppPhase.unpaired, _) => const PairScreen(),
        (AppPhase.paired, true) => const MeetScreen(),
        (AppPhase.paired, false) => const ThreadScreen(),
      },
    );
  }
}
