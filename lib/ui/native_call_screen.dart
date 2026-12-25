// Pure native Flutter voice & video call screen (replaces AndroidVoiceCall
// WebView + voice_runtime.js + call.html).
//
// - Zero WebView. The blurred conic orb is rasterised once (ConicOrb) and
//   only rotated/scaled per frame, driven by audioLevel.
// - Seamless switch between voice orb mode and video PiP mode in one tree.

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../media/call_media.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/orb.dart';

String formatCallClock(Duration d) {
  final mins = d.inMinutes.toString().padLeft(2, '0');
  final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$mins:$secs';
}

String _callStatus(CallPhase phase, Duration elapsed) => switch (phase) {
  CallPhase.live => formatCallClock(elapsed),
  CallPhase.reconnecting => '重连中…',
  CallPhase.ended => '已挂断',
  _ => '接通中…',
};

class NativeCallScreen extends StatefulWidget {
  const NativeCallScreen({
    super.key,
    required this.session,
    required this.onMinimize,
    required this.onEnded,
  });

  final CallSessionController session;
  final VoidCallback onMinimize;
  final VoidCallback onEnded;

  @override
  State<NativeCallScreen> createState() => _NativeCallScreenState();
}

class _NativeCallScreenState extends State<NativeCallScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _spin =
      AnimationController(vsync: this, duration: const Duration(seconds: 9))..repeat();
  final TextEditingController _text = TextEditingController();
  bool _typingOpen = false;
  bool _endDispatched = false;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_checkEnded);
  }

  void _checkEnded() {
    if (!_endDispatched && widget.session.snapshot.phase == CallPhase.ended) {
      _endDispatched = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onEnded();
      });
    }
  }

  @override
  void dispose() {
    widget.session.removeListener(_checkEnded);
    _spin.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _sendText() async {
    final value = _text.text.trim();
    if (value.isEmpty) return;
    _text.clear();
    await widget.session.sendText(value);
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return AnimatedBuilder(
      animation: widget.session,
      builder: (context, _) {
        final snap = widget.session.snapshot;
        return Scaffold(
          backgroundColor: t.bg,
          resizeToAvoidBottomInset: true,
          body: DecoratedBox(
            decoration: BoxDecoration(
              gradient: t.isDark
                  ? t.pageGradient
                  : const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFFEFEBFF), Color(0xFFF7F5FB), Color(0xFFFBF6F2)],
                      stops: [0, .45, 1],
                    ),
            ),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                child: Column(
                  children: [
                    _buildTopBar(t, snap),
                    Expanded(
                      child: snap.videoEnabled
                          ? Padding(padding: const EdgeInsets.only(top: 18), child: _buildVideoStage(context, t, snap))
                          : _buildVoiceStage(t, snap),
                    ),
                    if (_typingOpen) ...[
                      const SizedBox(height: 12),
                      _CallTextComposer(controller: _text, onSubmit: _sendText),
                    ],
                    const SizedBox(height: 18),
                    _buildActionBar(t, snap),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopBar(PaTokens t, CallMediaSnapshot snap) {
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          RoundButton(icon: PaIcons.chevronDown, label: '收起到后台', onTap: widget.onMinimize),
          const Spacer(),
          Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: t.card.withValues(alpha: .75),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AgentAvatar(path: widget.session.avatarPath, size: 20, radius: 10),
                const SizedBox(width: 8),
                ValueListenableBuilder<Duration>(
                  valueListenable: widget.session.elapsed,
                  builder: (_, elapsed, _) {
                    final suffix = _callStatus(snap.phase, elapsed);
                    return Text(
                      '${widget.session.agentName} · $suffix',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: t.text2),
                    );
                  },
                ),
              ],
            ),
          ),
          const Spacer(),
          RoundButton(
            icon: PaIcons.camera,
            label: snap.videoEnabled ? '关闭视频' : '开启视频',
            bg: snap.videoEnabled ? t.ink : null,
            fg: snap.videoEnabled ? t.onInk : null,
            onTap: () => unawaited(widget.session.toggleVideo()),
          ),
        ],
      ),
    );
  }

  Widget _buildVoiceStage(PaTokens t, CallMediaSnapshot snap) {
    final status = switch (snap.phase) {
      CallPhase.connecting => '正在接通…',
      CallPhase.reconnecting => '网络抖了一下，正在接回来…',
      CallPhase.ended => '通话结束了',
      _ => null,
    };
    final speaking = snap.speaker == CallSpeakerMode.assistantSpeaking;
    return LayoutBuilder(builder: (context, box) {
      // With the keyboard up the full-size orb would push her reply off screen.
      final tight = box.maxHeight < 400;
      final orb = _CallOrb(spin: _spin, level: widget.session.audioLevel, muted: snap.muted);
      return SingleChildScrollView(
        child: Column(
          children: [
            SizedBox(height: tight ? 24 : 52),
            Semantics(
              button: speaking,
              label: speaking ? '打断她' : null,
              child: GestureDetector(
                onTap: speaking ? () => unawaited(widget.session.interrupt()) : null,
                child: tight ? SizedBox.square(dimension: 88, child: FittedBox(child: orb)) : orb,
              ),
            ),
            SizedBox(height: tight ? 20 : 40),
            if (status != null || snap.notice != null) ...[
              Text(snap.notice ?? status!, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: t.muted)),
              const SizedBox(height: 10),
            ],
            if (snap.assistantCaption.isNotEmpty)
              Text(
                snap.assistantCaption,
                textAlign: TextAlign.center,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, height: 32 / 22, fontWeight: FontWeight.w600, letterSpacing: -.2, color: t.ink),
              ),
            if (snap.userCaption.isNotEmpty) ...[
              const SizedBox(height: 10),
              _UserCaption(text: snap.userCaption, live: snap.speaker == CallSpeakerMode.userSpeaking),
            ],
            if (snap.tasks.isNotEmpty) ...[
              const SizedBox(height: 20),
              _TaskListCard(tasks: snap.tasks, onCancel: widget.session.cancelTask),
            ],
          ],
        ),
      );
    });
  }

  Widget _buildVideoStage(BuildContext context, PaTokens t, CallMediaSnapshot snap) {
    return ClipRRect(
      borderRadius: Pa.r22,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RepaintBoundary(child: widget.session.buildRemoteVideo(context)),
          Positioned(
            right: 12,
            top: 12,
            width: 96,
            height: 136,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: Colors.white24, width: 1.5),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: RepaintBoundary(child: widget.session.buildLocalVideo(context)),
              ),
            ),
          ),
          if (snap.assistantCaption.isNotEmpty)
            Positioned(
              left: 14,
              right: 14,
              bottom: 14,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: const Color(0xB815161E), borderRadius: BorderRadius.circular(16)),
                child: Text(
                  snap.assistantCaption,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.4),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildActionBar(PaTokens t, CallMediaSnapshot snap) {
    Widget side(PaIconData icon, String label, bool on, VoidCallback onTap) => RoundButton(
          icon: icon,
          label: label,
          size: 60,
          iconSize: 24,
          bg: on ? t.ink : t.card,
          fg: on ? t.onInk : t.ink,
          onTap: onTap,
        );
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        side(PaIcons.mic, snap.muted ? '取消静音' : '静音', snap.muted, () => unawaited(widget.session.toggleMute())),
        const SizedBox(width: 28),
        RoundButton(
          icon: PaIcons.hangup,
          label: '挂断',
          size: 76,
          iconSize: 30,
          bg: t.isDark ? t.danger : const Color(0xFF15161E),
          fg: Colors.white,
          shadow: const [BoxShadow(color: Color(0x4715161E), blurRadius: 26, offset: Offset(0, 12))],
          onTap: () => unawaited(widget.session.hangup()),
        ),
        const SizedBox(width: 28),
        side(PaIcons.keyboard, '改成打字', _typingOpen, () => setState(() => _typingOpen = !_typingOpen)),
      ],
    );
  }
}

/// NewCall orb: halo + cached blurred conic disc + highlight/shade, scaled
/// by the live audio level (transform only).
class _CallOrb extends StatelessWidget {
  const _CallOrb({required this.spin, required this.level, required this.muted});
  final AnimationController spin;
  final ValueListenable<double> level;
  final bool muted;

  static const _colors = [
    Color(0xFF4655D4),
    Color(0xFF8A72FF),
    Color(0xFFFF9DB8),
    Color(0xFFFFC79A),
    Color(0xFF7FD3FF),
    Color(0xFF4655D4),
  ];
  static const _mutedColors = [Color(0xFF8A8B99), Color(0xFFA8A9B8), Color(0xFF7B7C8C), Color(0xFF8A8B99)];

  @override
  Widget build(BuildContext context) {
    final orb = Container(
      width: 204,
      height: 204,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: Color(0x4D5046C8), blurRadius: 60, offset: Offset(0, 30))],
      ),
      child: Stack(children: [
        ConicOrb(diameter: 204, blur: 28, spin: spin, colors: muted ? _mutedColors : _colors),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: Alignment(-.32, -.44),
                radius: .9,
                colors: [Color(0xD9FFFFFF), Color(0x33FFFFFF), Color(0x00FFFFFF)],
                stops: [0, .22, .45],
              ),
            ),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                center: Alignment(.4, .7),
                radius: .78,
                colors: [Color(0x591E1478), Color(0x001E1478)],
                stops: [0, .55],
              ),
            ),
          ),
        ),
      ]),
    );
    return SizedBox.square(
      dimension: 230,
      child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
        Positioned(
          left: -36,
          top: -36,
          right: -36,
          bottom: -36,
          child: BreathingGlow(
            diameter: 302,
            breath: _breathOf(spin),
            colors: const [Color(0x598C78FF), Color(0x2EFFAA8C), Color(0x00FFFFFF)],
            stops: const [0, .45, .7],
          ),
        ),
        RepaintBoundary(
          child: ValueListenableBuilder<double>(
            valueListenable: level,
            builder: (_, v, child) => Transform.scale(scale: 1 + (muted ? 0 : v.clamp(0, 1) * .06), child: child),
            child: orb,
          ),
        ),
      ]),
    );
  }
}

/// A 3.2 s triangle breath derived from the 9 s spin controller, so the call
/// screen needs a single ticker. Memoised so rebuilds keep the same object.
final _breaths = Expando<Animation<double>>();
Animation<double> _breathOf(AnimationController c) => _breaths[c] ??= MappedAnimation(c, (v) {
      final t = (v * 9 / 3.2) % 1;
      return t < .5 ? t * 2 : 2 - t * 2;
    });

class _UserCaption extends StatefulWidget {
  const _UserCaption({required this.text, required this.live});
  final String text;
  final bool live;
  @override
  State<_UserCaption> createState() => _UserCaptionState();
}

class _UserCaptionState extends State<_UserCaption> {
  Timer? _blink;
  bool _on = true;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(_UserCaption old) {
    super.didUpdateWidget(old);
    if (old.live != widget.live) _sync();
  }

  void _sync() {
    _blink?.cancel();
    _on = true;
    if (widget.live) _blink = Timer.periodic(const Duration(milliseconds: 500), (_) => setState(() => _on = !_on));
  }

  @override
  void dispose() {
    _blink?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = PaTokens.of(context).title2;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: widget.text),
        if (widget.live)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Container(
              width: 2,
              height: 18,
              margin: const EdgeInsets.only(left: 2),
              color: _on ? color : Colors.transparent,
            ),
          ),
      ]),
      textAlign: TextAlign.center,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 17, height: 26 / 17, color: color),
    );
  }
}

/// Compact floating pill shown while a live native call is minimized.
class ActiveCallPill extends StatelessWidget {
  const ActiveCallPill({
    super.key,
    required this.session,
    required this.onRestore,
    required this.onHangup,
  });

  final CallSessionController session;
  final VoidCallback onRestore;
  final VoidCallback onHangup;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Material(
      color: t.ink,
      shape: const StadiumBorder(),
      elevation: 6,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onRestore,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 8, height: 8, decoration: BoxDecoration(color: t.green, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              ListenableBuilder(
                listenable: Listenable.merge([session, session.elapsed]),
                builder: (_, _) => Text(
                  '${session.agentName} · ${_callStatus(session.snapshot.phase, session.elapsed.value)}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: t.isDark ? const Color(0xFF111218) : Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: onHangup,
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(color: t.danger, shape: BoxShape.circle),
                  child: const Center(child: PaIcon(PaIcons.hangup, size: 15, color: Colors.white)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskListCard extends StatelessWidget {
  const _TaskListCard({required this.tasks, required this.onCancel});
  final List<CallTaskItem> tasks;
  final Future<void> Function(String taskId) onCancel;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: t.card, borderRadius: Pa.r20, boxShadow: t.cardShadow),
      child: Column(
        children: [
          for (var i = 0; i < tasks.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            Row(
              children: [
                if (tasks[i].running)
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: t.brand,
                      backgroundColor: const Color(0xFFE2E0F5),
                    ),
                  )
                else
                  Container(
                    width: 20,
                    height: 20,
                    decoration: const BoxDecoration(color: Pa.green, shape: BoxShape.circle),
                    child: const Center(child: PaIcon(PaIcons.check, size: 12, color: Colors.white)),
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tasks[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: t.ink),
                  ),
                ),
                if (tasks[i].running)
                  PaButton('取消', kind: BtnKind.text, height: 28, fontSize: 13, fg: t.muted,
                      onTap: () => unawaited(onCancel(tasks[i].id))),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _CallTextComposer extends StatelessWidget {
  const _CallTextComposer({required this.controller, required this.onSubmit});
  final TextEditingController controller;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      height: 52,
      padding: const EdgeInsets.fromLTRB(16, 4, 6, 4),
      decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(26), boxShadow: t.inputShadow),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller,
              autofocus: true,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => onSubmit(),
              style: TextStyle(fontSize: 16, color: t.ink),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: '打字跟她说…',
                hintStyle: TextStyle(fontSize: 16, color: t.placeholder),
              ),
            ),
          ),
          RoundButton(icon: PaIcons.arrowUp, label: '发送', size: 40, iconSize: 18, bg: t.ink, fg: t.onInk, shadow: const [], onTap: onSubmit),
        ],
      ),
    );
  }
}
