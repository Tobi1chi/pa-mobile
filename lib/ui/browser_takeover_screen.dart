// Native Flutter browser watching & takeover screen (replaces WebWatch +
// WebYou HTML artboards in a single persistent widget tree).
//
// Highlights:
// - Shares one video surface across read-only / waiting / takeover / landscape
//   transitions so the MoQ stream never drops on mode switch.
// - InteractiveViewer pinch-to-zoom + pan with a lightweight CustomPainter
//   minimap isolated inside a RepaintBoundary.
// - Pointer gesture capture & text/SMS input are mounted ONLY while GT-04
//   server lease is active (`controller.canWrite`).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../media/browser_media.dart';
import 'theme.dart';
import 'widgets/common.dart';

class BrowserTakeoverScreen extends StatefulWidget {
  const BrowserTakeoverScreen({
    super.key,
    required this.port,
    this.initialTaskId,
    this.enableSmsConsent = false,
  });

  final BrowserMediaPort port;
  final String? initialTaskId;
  final bool enableSmsConsent;

  @override
  State<BrowserTakeoverScreen> createState() => _BrowserTakeoverScreenState();
}

class _BrowserTakeoverScreenState extends State<BrowserTakeoverScreen> {
  static const _sms = MethodChannel('dev.paopen.pa_mobile/sms');
  late final BrowserSessionController _controller = BrowserSessionController(widget.port);
  final TransformationController _transform = TransformationController();
  final TextEditingController _textInput = TextEditingController();
  bool _landscape = false;
  Offset? _lastTapNormalized;
  Timer? _tapFlashTimer;
  String? _smsLeaseId;

  // Dragging scrolls the page. Zoomed in, it moves the picture instead.
  bool _zoomed = false;
  double _scrollBy = 0;
  Offset _scrollAt = Offset.zero;
  Timer? _scrollTimer;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransform);
    _controller.addListener(_cancelSmsOnLeaseChange);
    unawaited(_controller.connect(initialTaskId: widget.initialTaskId));
  }

  @override
  void dispose() {
    _controller.removeListener(_cancelSmsOnLeaseChange);
    _cancelSms();
    _tapFlashTimer?.cancel();
    _scrollTimer?.cancel();
    if (_landscape) {
      unawaited(SystemChrome.setPreferredOrientations(const []));
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _transform.dispose();
    _textInput.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _cancelSmsOnLeaseChange() {
    final waiting = _smsLeaseId;
    if (waiting != null && (!_controller.canWrite || _controller.lease?.leaseId != waiting)) {
      _cancelSms();
    }
  }

  void _cancelSms() {
    if (_smsLeaseId == null) return;
    _smsLeaseId = null;
    unawaited(_sms.invokeMethod<void>('cancel'));
  }

  Future<void> _readSms() async {
    final leaseId = _controller.lease?.leaseId;
    if (!_controller.canWrite || leaseId == null || _smsLeaseId != null) return;
    setState(() => _smsLeaseId = leaseId);
    try {
      final code = await _sms.invokeMethod<String>('start');
      if (!mounted || _smsLeaseId != leaseId || _controller.lease?.leaseId != leaseId) return;
      if (code != null) _controller.setDetectedSmsCode(code);
    } on PlatformException {
      // Manual entry remains available in the current window.
    } finally {
      if (mounted && _smsLeaseId == leaseId) setState(() => _smsLeaseId = null);
    }
  }

  Future<void> _toggleLandscape() async {
    final next = !_landscape;
    setState(() => _landscape = next);
    if (next) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      await SystemChrome.setPreferredOrientations(const []);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void _resetZoom() {
    _transform.value = Matrix4.identity();
  }

  Future<void> _handleSurfaceTap(TapUpDetails details, Size surfaceSize) async {
    if (!_controller.canWrite || surfaceSize.width <= 0 || surfaceSize.height <= 0) return;
    final nx = (details.localPosition.dx / surfaceSize.width).clamp(0.0, 1.0);
    final ny = (details.localPosition.dy / surfaceSize.height).clamp(0.0, 1.0);
    _flashTap(Offset(nx, ny));
    await _controller.sendPointer(BrowserPointerEvent(kind: BrowserPointerKind.tap, nx: nx, ny: ny));
  }

  Future<void> _handleLongPress(LongPressStartDetails details, Size surfaceSize) async {
    if (!_controller.canWrite || surfaceSize.width <= 0 || surfaceSize.height <= 0) return;
    final nx = (details.localPosition.dx / surfaceSize.width).clamp(0.0, 1.0);
    final ny = (details.localPosition.dy / surfaceSize.height).clamp(0.0, 1.0);
    _flashTap(Offset(nx, ny));
    await _controller.sendPointer(BrowserPointerEvent(kind: BrowserPointerKind.longPress, nx: nx, ny: ny));
  }

  void _onTransform() {
    final zoomed = _transform.value.getMaxScaleOnAxis() > 1.02;
    if (zoomed != _zoomed) setState(() => _zoomed = zoomed);
  }

  /// The host opens a connection per event, so a drag is sent in steps.
  void _handleScroll(DragUpdateDetails details, Size surfaceSize) {
    if (!_controller.canWrite || surfaceSize.width <= 0 || surfaceSize.height <= 0) return;
    _scrollBy -= details.delta.dy / surfaceSize.height;
    _scrollAt = Offset(details.localPosition.dx / surfaceSize.width, details.localPosition.dy / surfaceSize.height);
    _scrollTimer ??= Timer(const Duration(milliseconds: 100), _flushScroll);
  }

  void _flushScroll() {
    _scrollTimer?.cancel();
    _scrollTimer = null;
    final by = _scrollBy;
    _scrollBy = 0;
    if (by == 0) return;
    unawaited(_controller.sendPointer(
      BrowserPointerEvent(kind: BrowserPointerKind.scroll, nx: _scrollAt.dx, ny: _scrollAt.dy, deltaY: by),
    ));
  }

  void _flashTap(Offset normalized) {
    _tapFlashTimer?.cancel();
    setState(() => _lastTapNormalized = normalized);
    _tapFlashTimer = Timer(const Duration(milliseconds: 360), () {
      if (mounted) setState(() => _lastTapNormalized = null);
    });
  }

  Future<void> _submitText() async {
    final text = _textInput.text;
    if (text.isEmpty) return;
    final ok = await _controller.sendText(text);
    if (ok && mounted) _textInput.clear();
  }

  Future<void> _requestTakeover() async {
    await _controller.requestTakeover();
    if (!mounted) return;
    final snapshot = _controller.snapshot;
    if (snapshot.error case final String message when snapshot.mode != BrowserControlMode.disconnected) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  /// Two-line page title (§3.16): task / what she is doing now, or — while
  /// you hold the page — what she needs / where she stopped.
  (String, String) _titlesFor(BrowserMediaSnapshot snap) {
    final task = snap.activeTask;
    final steps = task?.steps ?? const <BrowserStepInfo>[];
    final current = steps.indexWhere((s) => s.state == BrowserStepState.active || s.state == BrowserStepState.approval);
    if (snap.mode == BrowserControlMode.takenOver) {
      return (
        task?.handoffReason ?? task?.title ?? '浏览器画面',
        current >= 0 ? '她停在第 ${current + 1} 步等你' : '她在等你',
      );
    }
    final active = steps.where((s) => s.state == BrowserStepState.active).firstOrNull;
    final doing = snap.mode == BrowserControlMode.watching && active != null ? '她在${active.title}' : _subtitleFor(snap);
    return (task?.title ?? '浏览器画面', doing);
  }

  String _subtitleFor(BrowserMediaSnapshot snap) => switch (snap.mode) {
        BrowserControlMode.connecting => '正在连接画面…',
        BrowserControlMode.watching => snap.activeTask?.handoffReason ?? '她在操作',
        BrowserControlMode.paused => '已暂停 · 等待你决定',
        BrowserControlMode.requestingTakeover => '等她停在安全步骤…',
        BrowserControlMode.takenOver => '你已接管 · 可直接点击输入',
        BrowserControlMode.handingBack => '正在交还给她…',
        BrowserControlMode.disconnected => snap.error ?? '画面连接已断开',
      };

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final snap = _controller.snapshot;
        final canWrite = _controller.canWrite;
        final task = snap.activeTask;
        final modeColor = switch (snap.mode) {
          BrowserControlMode.takenOver => const Color(0xFFB07A2E),
          BrowserControlMode.disconnected => t.danger,
          _ => const Color(0xFF7E7BA3),
        };

        return Scaffold(
          backgroundColor: t.bg,
          resizeToAvoidBottomInset: true,
          body: PaBackdrop(
            child: SafeArea(
              child: _landscape
                  ? _buildLandscapeLayout(context, t, snap, canWrite)
                  : _buildPortraitLayout(context, t, snap, task, canWrite, modeColor),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLandscapeLayout(
    BuildContext context,
    PaTokens t,
    BrowserMediaSnapshot snap,
    bool canWrite,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: _buildViewportCard(context, t, snap, canWrite, expandHeight: true),
        ),
        Positioned(
          top: 18,
          right: 18,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canWrite)
                PaButton(
                  '交还给她',
                  kind: BtnKind.primary,
                  icon: PaIcons.handBack,
                  height: 40,
                  onTap: _controller.busy ? null : _controller.handBack,
                )
              else if (snap.activeTask?.supportsTakeover == true &&
                  (snap.mode == BrowserControlMode.watching || snap.mode == BrowserControlMode.paused))
                PaButton(
                  '我来',
                  kind: BtnKind.primary,
                  icon: PaIcons.hand,
                  height: 40,
                  onTap: _controller.busy ? null : _requestTakeover,
                ),
              const SizedBox(width: 8),
              RoundButton(icon: PaIcons.rotate, label: '退出横屏', onTap: _toggleLandscape),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPortraitLayout(
    BuildContext context,
    PaTokens t,
    BrowserMediaSnapshot snap,
    BrowserTaskInfo? task,
    bool canWrite,
    Color modeColor,
  ) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Row(
            children: [
              RoundButton(icon: PaIcons.back, label: '返回', onTap: () => Navigator.maybePop(context)),
              const Spacer(),
              RoundButton(icon: PaIcons.rotate, label: '横屏看', onTap: _toggleLandscape),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _titlesFor(snap).$1,
                      style: PaText.title.copyWith(color: t.ink),
                    ),
                    Text(
                      _titlesFor(snap).$2,
                      style: PaText.title.copyWith(color: modeColor),
                    ),
                  ],
                ),
              ),
              if (snap.tasks.length > 1 && !canWrite) ...[
                const SizedBox(height: 12),
                _WindowTabs(
                  tasks: snap.tasks,
                  activeTaskId: task?.taskId,
                  onSelect: _controller.selectTask,
                ),
              ],
              const SizedBox(height: 14),
              _buildViewportCard(context, t, snap, canWrite, expandHeight: false),
              if (canWrite) ...[
                const SizedBox(height: 14),
                if (_controller.pendingSmsCode != null) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _SmsCodeChip(
                      code: _controller.pendingSmsCode!,
                      onInject: _controller.injectPendingSmsCode,
                    ),
                  ),
                  const SizedBox(height: 10),
                ] else if (widget.enableSmsConsent) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: PaButton(
                      _smsLeaseId == null ? '读取短信验证码' : '正在等待短信…',
                      kind: BtnKind.text,
                      icon: PaIcons.chat,
                      height: 40,
                      fontSize: 14,
                      fg: t.accent,
                      onTap: _smsLeaseId == null ? _readSms : null,
                    ),
                  ),
                ],
                _RemoteTextBar(
                  controller: _textInput,
                  onSubmit: _submitText,
                ),
                const SizedBox(height: 10),
                Row(children: [
                  for (final (label, key) in const [('删一个字', BrowserKey.backspace), ('回车', BrowserKey.enter)]) ...[
                    PaButton(
                      label,
                      kind: BtnKind.secondary,
                      bg: t.card,
                      height: 40,
                      fontSize: 14,
                      onTap: () => unawaited(_controller.sendKey(key)),
                    ),
                    const SizedBox(width: 8),
                  ],
                ]),
              ] else if (task != null && task.steps.isNotEmpty) ...[
                const SizedBox(height: 14),
                _StepsCard(steps: task.steps),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 18),
          child: _buildBottomBar(t, snap, canWrite),
        ),
      ],
    );
  }

  Widget _buildViewportCard(
    BuildContext context,
    PaTokens t,
    BrowserMediaSnapshot snap,
    bool canWrite, {
    required bool expandHeight,
  }) {
    final aspect = snap.videoAspectRatio ?? snap.activeTask?.viewportAspectRatio ?? (1440 / 900);
    final viewport = ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final outer = constraints.biggest;
          final size = applyBoxFit(BoxFit.contain, Size(aspect, 1), outer).destination;
          final rect = Alignment.center.inscribe(size, Offset.zero & outer);
          return Stack(
            fit: StackFit.expand,
            children: [
              InteractiveViewer(
                transformationController: _transform,
                minScale: 1.0,
                maxScale: 3.5,
                panEnabled: true,
                scaleEnabled: true,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(child: _controller.buildVideoSurface(context)),
                    if (canWrite)
                      Positioned.fromRect(
                        rect: rect,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTapUp: (d) => unawaited(_handleSurfaceTap(d, size)),
                          onLongPressStart: (d) => unawaited(_handleLongPress(d, size)),
                          onVerticalDragUpdate: _zoomed ? null : (d) => _handleScroll(d, size),
                          onVerticalDragEnd: _zoomed ? null : (_) => _flushScroll(),
                        ),
                      ),
                    if (_lastTapNormalized != null && canWrite)
                      Positioned(
                        left: rect.left + (_lastTapNormalized!.dx * size.width) - 14,
                        top: rect.top + (_lastTapNormalized!.dy * size.height) - 14,
                        child: IgnorePointer(
                          child: Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: t.amberBright.withValues(alpha: .28),
                              border: Border.all(color: t.amberBright, width: 2),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Positioned(
                left: 10,
                top: 10,
                child: _ControlBadge(mode: snap.mode),
              ),
              Positioned(
                right: 10,
                bottom: 10,
                child: RepaintBoundary(
                  child: AnimatedBuilder(
                    animation: _transform,
                    builder: (_, _) {
                      final scale = _transform.value.getMaxScaleOnAxis();
                      if (scale <= 1.02) return const SizedBox.shrink();
                      return GestureDetector(
                        onTap: _resetZoom,
                        child: CustomPaint(
                          size: const Size(72, 45),
                          painter: _ViewportMinimapPainter(
                            matrix: _transform.value,
                            viewportSize: size,
                            accent: canWrite ? t.amberBright : t.accent,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: t.card,
        borderRadius: Pa.r22,
        boxShadow: canWrite
            ? [
                BoxShadow(color: t.amberBright, spreadRadius: 3),
                const BoxShadow(color: Color(0x38C27814), blurRadius: 34, offset: Offset(0, 14)),
              ]
            : t.cardShadow,
      ),
      child: expandHeight ? viewport : AspectRatio(aspectRatio: aspect, child: viewport),
    );
  }

  Widget _buildBottomBar(PaTokens t, BrowserMediaSnapshot snap, bool canWrite) {
    if (snap.mode == BrowserControlMode.disconnected) {
      return PaButton(
        '重新连接画面',
        kind: BtnKind.primary,
        icon: PaIcons.sync,
        height: 56,
        fontSize: 16,
        expand: true,
        shadow: true,
        onTap: () => _controller.connect(initialTaskId: snap.activeTaskId),
      );
    }
    if (canWrite || snap.mode == BrowserControlMode.handingBack) {
      return PaButton(
        snap.mode == BrowserControlMode.handingBack ? '正在交还…' : '好了，交还给她',
        kind: BtnKind.primary,
        icon: PaIcons.handBack,
        height: 56,
        fontSize: 16,
        expand: true,
        shadow: true,
        busy: snap.mode == BrowserControlMode.handingBack,
        onTap: _controller.busy ? null : _controller.handBack,
      );
    }
    final paused = snap.mode == BrowserControlMode.paused;
    final requesting = snap.mode == BrowserControlMode.requestingTakeover;
    if (snap.activeTask?.supportsTakeover == false) return const SizedBox.shrink();
    return Row(
      children: [
        Expanded(
          flex: 10,
          child: PaButton(
            paused ? '继续' : '暂停',
            kind: BtnKind.secondary,
            bg: t.card,
            icon: paused ? PaIcons.play : PaIcons.pause,
            height: 56,
            fontSize: 16,
            expand: true,
            onTap: _controller.busy || requesting ? null : _controller.togglePause,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 16,
          child: PaButton(
            requesting ? '等她停手…' : '我来',
            kind: BtnKind.primary,
            icon: PaIcons.hand,
            height: 56,
            fontSize: 16,
            expand: true,
            shadow: true,
            busy: requesting,
            onTap: _controller.busy || requesting ? null : _requestTakeover,
          ),
        ),
      ],
    );
  }
}

class _ControlBadge extends StatelessWidget {
  const _ControlBadge({required this.mode});
  final BrowserControlMode mode;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final (label, bg, dotColor) = switch (mode) {
      BrowserControlMode.takenOver => ('你在操作', t.amberBright, Colors.white),
      BrowserControlMode.requestingTakeover => ('等待停手', const Color(0xCC15161E), t.amberBright),
      BrowserControlMode.paused => ('已暂停', const Color(0xCC15161E), const Color(0xFFB0B1BD)),
      BrowserControlMode.disconnected => ('已断开', t.danger, Colors.white),
      _ => ('她在操作', const Color(0xB815161E), const Color(0xFF8F8AFF)),
    };
    return Container(
      height: 26,
      padding: const EdgeInsets.only(left: 8, right: 10),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(13)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }
}

class _WindowTabs extends StatelessWidget {
  const _WindowTabs({required this.tasks, required this.activeTaskId, required this.onSelect});
  final List<BrowserTaskInfo> tasks;
  final String? activeTaskId;
  final Future<void> Function(String taskId) onSelect;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: tasks.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) {
          final item = tasks[i];
          final selected = item.taskId == activeTaskId;
          return Material(
            color: selected ? t.ink : t.card,
            shape: const StadiumBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => unawaited(onSelect(item.taskId)),
              child: Padding(
                padding: const EdgeInsets.only(left: 10, right: 14),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: selected ? Pa.green : t.placeholder,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected ? (t.isDark ? const Color(0xFF111218) : Colors.white) : t.ink2,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      item.statusLabel,
                      style: TextStyle(
                        fontSize: 14,
                        color: selected
                            ? (t.isDark ? const Color(0x99111218) : const Color(0xAAFFFFFF))
                            : t.muted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StepsCard extends StatelessWidget {
  const _StepsCard({required this.steps});
  final List<BrowserStepInfo> steps;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(color: t.card, borderRadius: Pa.r22, boxShadow: t.cardShadow),
      child: Column(
        children: [
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: t.divider),
            SizedBox(
              height: 46,
              child: Row(
                children: [
                  _StepDot(state: steps[i].state),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      steps[i].title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: steps[i].state == BrowserStepState.active ? FontWeight.w600 : FontWeight.w400,
                        color: switch (steps[i].state) {
                          BrowserStepState.pending => t.placeholder,
                          BrowserStepState.completed => t.muted,
                          BrowserStepState.approval => t.text2,
                          BrowserStepState.active => t.ink,
                        },
                      ),
                    ),
                  ),
                  if (steps[i].detail.isNotEmpty)
                    Text(
                      steps[i].detail,
                      style: TextStyle(
                        fontSize: 13,
                        color: steps[i].state == BrowserStepState.approval
                            ? t.amber
                            : steps[i].state == BrowserStepState.active
                                ? const Color(0xFF3E4BD0)
                                : t.muted,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepDot extends StatelessWidget {
  const _StepDot({required this.state});
  final BrowserStepState state;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return switch (state) {
      BrowserStepState.completed => Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: t.greenSoft, shape: BoxShape.circle),
          child: Center(child: PaIcon(PaIcons.check, size: 13, color: t.greenText)),
        ),
      BrowserStepState.active => Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: t.card,
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFF5A55E8), width: 3),
          ),
        ),
      BrowserStepState.approval => Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: t.amberSoft, shape: BoxShape.circle),
          child: Center(child: PaIcon(PaIcons.lock, size: 12, color: t.amber)),
        ),
      BrowserStepState.pending => Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(color: t.fill, shape: BoxShape.circle),
        ),
    };
  }
}

class _SmsCodeChip extends StatelessWidget {
  const _SmsCodeChip({required this.code, required this.onInject});
  final String code;
  final Future<bool> Function() onInject;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Pressable(
      onTap: () => unawaited(onInject()),
      semanticLabel: '填入短信验证码 $code',
      child: Container(
        height: 40,
        padding: const EdgeInsets.only(left: 12, right: 16),
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: BorderRadius.circular(20),
          boxShadow: const [
            BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
            BoxShadow(color: Color(0x335A55E8), blurRadius: 22, offset: Offset(0, 10)),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(color: t.greenSoft, shape: BoxShape.circle),
              child: Center(child: PaIcon(PaIcons.chat, size: 13, color: t.greenText)),
            ),
            const SizedBox(width: 10),
            Text('短信', style: TextStyle(fontSize: 15, color: t.muted)),
            const SizedBox(width: 10),
            Text(
              code,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: 2,
                color: t.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RemoteTextBar extends StatelessWidget {
  const _RemoteTextBar({required this.controller, required this.onSubmit});
  final TextEditingController controller;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      height: 56,
      padding: const EdgeInsets.fromLTRB(20, 6, 6, 6),
      decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(28), boxShadow: t.cardShadow),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSubmit(),
              style: TextStyle(fontSize: 16, color: t.ink),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: '打字发到网页里',
                hintStyle: TextStyle(fontSize: 16, color: t.placeholder),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (_, v, _) {
              final has = v.text.isNotEmpty;
              return RoundButton(
                icon: PaIcons.arrowUpBold,
                label: '发到网页',
                size: 44,
                iconSize: 18,
                bg: has ? t.ink : t.fill,
                fg: has ? t.onInk : t.placeholder,
                shadow: const [],
                onTap: has ? onSubmit : null,
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ViewportMinimapPainter extends CustomPainter {
  const _ViewportMinimapPainter({
    required this.matrix,
    required this.viewportSize,
    required this.accent,
  });

  final Matrix4 matrix;
  final Size viewportSize;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final bgPaint = Paint()..color = const Color(0x9915161E);
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(6));
    canvas.drawRRect(rrect, bgPaint);

    final borderPaint = Paint()
      ..color = const Color(0xAAFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    canvas.drawRRect(rrect, borderPaint);

    if (viewportSize.width <= 0 || viewportSize.height <= 0) return;
    final scale = matrix.getMaxScaleOnAxis().clamp(1.0, 10.0);
    final tx = matrix.storage[12];
    final ty = matrix.storage[13];

    final fracW = (1.0 / scale).clamp(0.1, 1.0);
    final fracH = (1.0 / scale).clamp(0.1, 1.0);
    final fracX = ((-tx) / (viewportSize.width * scale)).clamp(0.0, 1.0 - fracW);
    final fracY = ((-ty) / (viewportSize.height * scale)).clamp(0.0, 1.0 - fracH);

    final viewRect = Rect.fromLTWH(
      fracX * size.width,
      fracY * size.height,
      fracW * size.width,
      fracH * size.height,
    );
    canvas.drawRect(viewRect, Paint()..color = accent.withValues(alpha: .35));
    canvas.drawRect(
      viewRect,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _ViewportMinimapPainter old) =>
      old.matrix != matrix || old.viewportSize != viewportSize || old.accent != accent;
}
