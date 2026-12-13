// Incoming call screens: 急事来电 (NewUrgent, tier 4 / urgent tone) and
// 想你来电 (NewMissYou, gentle tone).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../notify/tier_policy.dart';
import '../protocol/frames.dart';
import '../store/thread_store.dart';
import 'app.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/orb.dart';

/// Lines of the call's text: title, subtitle, then the rest.
List<String> _lines(String markdown) =>
    plainText(markdown).split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();

class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.itemKey});
  final String itemKey;
  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    HapticFeedback.heavyImpact();
  }

  bool _live(ThreadItem item) => item.deliver.callExpiresAt != null;

  Future<void> _later(ThreadItem item) async {
    if (_busy) return;
    final c = PaScope.read(context);
    if (_live(item)) {
      _busy = true;
      try {
        await c.respondToCall(widget.itemKey, answer: false);
      } catch (_) {
        await c.notifier.cancel(widget.itemKey);
      }
    } else {
      // A tier-4 notice without a voice session waits in the thread.
      await c.notifier.cancel(widget.itemKey);
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _answer(ThreadItem item) async {
    if (_busy) return;
    final c = PaScope.read(context);
    if (!_live(item)) {
      await c.notifier.cancel(widget.itemKey);
      if (mounted) Navigator.pop(context);
      return;
    }
    setState(() => _busy = true);
    try {
      await c.notifier.cancel(widget.itemKey);
      if (!mounted) return;
      PaScope.startNativeCall(context, callKey: widget.itemKey);
      Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('来电已经结束，或暂时接不通')));
      setState(() => _busy = false);
    }
  }

  /// Quick reply on the gentle call: becomes a message, the call ends quietly.
  Future<void> _reply(ThreadItem item, String text) async {
    if (_busy) return;
    _busy = true;
    final c = PaScope.read(context);
    try {
      await c.sendMessage(text);
    } catch (_) {
      // Queued or failed sends stay visible in the thread.
    }
    try {
      await c.respondToCall(widget.itemKey, answer: false);
    } catch (_) {
      await c.notifier.cancel(widget.itemKey);
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final item = c.store.item(widget.itemKey);
    if (item == null || item.type != ItemType.deliver) {
      return const Scaffold(backgroundColor: Color(0xFF140C12));
    }
    final d = item.deliver;
    final gentle = d.callExpiresAt != null && d.callTone != 'urgent';
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: gentle ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
      child: gentle
        ? _MissYou(
            name: c.agentName,
            avatar: c.avatarPath,
            deliver: d,
            onLater: () => _later(item),
            onAnswer: () => _answer(item),
            onReply: (t) => _reply(item, t),
          )
        : _Urgent(
            name: c.agentName,
            avatar: c.avatarPath,
            item: item,
            live: _live(item),
            onLater: () => _later(item),
            onAnswer: () => _answer(item),
            onPick: (b) => c.pressButton(d.key, b.id),
          ),
    );
  }
}

// ---------------------------------------------------------------------------
// 急事来电

class _Urgent extends StatefulWidget {
  const _Urgent({
    required this.name,
    required this.avatar,
    required this.item,
    required this.live,
    required this.onLater,
    required this.onAnswer,
    required this.onPick,
  });
  final String name;
  final String? avatar;
  final ThreadItem item;
  final bool live;
  final VoidCallback onLater;
  final VoidCallback onAnswer;
  final ValueChanged<FrameButton> onPick;

  @override
  State<_Urgent> createState() => _UrgentState();
}

class _UrgentState extends State<_Urgent> with SingleTickerProviderStateMixin {
  late final _ring = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();

  @override
  void dispose() {
    _ring.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.item.deliver;
    final lines = _lines(d.text);
    final title = lines.isEmpty ? '有急事找你' : lines.first;
    final subtitle = lines.length > 1 ? lines[1] : null;
    final topic = lines.skip(2).join('\n');
    final chosen = widget.item.chosenButton;
    return Scaffold(
      backgroundColor: const Color(0xFF140C12),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -.6),
            radius: 1.1,
            colors: [Color(0xFF4A1E24), Color(0xFF22121A), Color(0xFF140C12)],
            stops: [0, .55, 1],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
            child: Column(children: [
              Expanded(
                child: SingleChildScrollView(
                  child: Column(children: [
                    Container(
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: const Color(0x2EFF5C48),
                        borderRadius: BorderRadius.circular(15),
                        border: Border.all(color: const Color(0x66FF7864)),
                      ),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(color: Color(0xFFFF5C48), shape: BoxShape.circle),
                        ),
                        const SizedBox(width: 8),
                        Text('急事 · ${widget.name}来电',
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFFFFB4A8))),
                      ]),
                    ),
                    const SizedBox(height: 56),
                    SizedBox.square(
                      dimension: 132,
                      child: Stack(clipBehavior: Clip.none, children: [
                        for (final phase in const [0.0, .5])
                          Positioned.fill(
                            child: RepaintBoundary(
                              child: _RingPulse(
                                ring: _ring,
                                phase: phase,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(40),
                                    border: Border.all(color: const Color(0xB3FF5C48), width: 2),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(40),
                            boxShadow: const [BoxShadow(color: Color(0x80000000), blurRadius: 40, offset: Offset(0, 16))],
                          ),
                          child: AgentAvatar(path: widget.avatar, size: 132, radius: 40),
                        ),
                      ]),
                    ),
                    const SizedBox(height: 36),
                    Text(title,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 30, height: 38 / 30, fontWeight: FontWeight.w600, color: Colors.white)),
                    if (subtitle != null) ...[
                      const SizedBox(height: 8),
                      Text(subtitle,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 17, height: 26 / 17, color: Color(0xBFFFFFFF))),
                    ],
                    if (topic.isNotEmpty || d.buttons.isNotEmpty) ...[
                      const SizedBox(height: 28),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        decoration: BoxDecoration(
                          color: const Color(0x14FFFFFF),
                          borderRadius: Pa.r22,
                          border: Border.all(color: const Color(0x1AFFFFFF)),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          const Text('通话主题', style: TextStyle(fontSize: 13, color: Color(0x99FFFFFF))),
                          if (topic.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 132),
                              child: SingleChildScrollView(
                                child: Text(topic, style: const TextStyle(fontSize: 15, height: 22 / 15, color: Colors.white)),
                              ),
                            ),
                          ],
                          if (d.buttons.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Row(children: [
                              for (final (i, b) in d.buttons.take(3).indexed) ...[
                                if (i > 0) const SizedBox(width: 8),
                                Expanded(child: _Option(button: b, chosen: chosen, onTap: () => widget.onPick(b))),
                              ],
                            ]),
                          ],
                        ]),
                      ),
                    ],
                  ]),
                ),
              ),
              const SizedBox(height: 16),
              Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                _CallAction(
                  icon: PaIcons.hangup,
                  label: '稍后',
                  bg: const Color(0x24FFFFFF),
                  fg: Colors.white,
                  labelColor: Colors.white,
                  onTap: widget.onLater,
                ),
                const SizedBox(width: 96),
                _CallAction(
                  icon: PaIcons.phone,
                  label: widget.live ? '接听' : '查看',
                  bg: Pa.green,
                  fg: Colors.white,
                  labelColor: Colors.white,
                  shadow: const [BoxShadow(color: Color(0x7334C759), blurRadius: 26, offset: Offset(0, 10))],
                  onTap: widget.onAnswer,
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({required this.button, required this.chosen, required this.onTap});
  final FrameButton button;
  final String? chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final picked = chosen == button.id;
    final parts = button.label.split('\n');
    return Opacity(
      opacity: chosen != null && !picked ? .45 : 1,
      child: Pressable(
        onTap: chosen == null ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: picked ? const Color(0x3334C759) : const Color(0x14FFFFFF),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              if (picked) ...[const PaIcon(PaIcons.check, size: 14, color: Colors.white), const SizedBox(width: 4)],
              Flexible(
                child: Text(parts.first,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: Colors.white)),
              ),
            ]),
            if (parts.length > 1) ...[
              const SizedBox(height: 2),
              Text(parts.skip(1).join(' '), style: const TextStyle(fontSize: 12, color: Color(0x99FFFFFF))),
            ],
          ]),
        ),
      ),
    );
  }
}

class _CallAction extends StatelessWidget {
  const _CallAction({
    required this.icon,
    required this.label,
    required this.bg,
    required this.fg,
    required this.labelColor,
    required this.onTap,
    this.size = 72,
    this.shadow,
  });
  final PaIconData icon;
  final String label;
  final Color bg;
  final Color fg;
  final Color labelColor;
  final VoidCallback onTap;
  final double size;
  final List<BoxShadow>? shadow;

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        Pressable(
          onTap: onTap,
          semanticLabel: label,
          scale: .94,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle, boxShadow: shadow),
            child: Center(child: PaIcon(icon, size: size * .4, color: fg)),
          ),
        ),
        const SizedBox(height: 10),
        Text(label, style: TextStyle(fontSize: 14, color: labelColor)),
      ]);
}

// ---------------------------------------------------------------------------
// 想你来电

const _missInk = Color(0xFF2A1F2D);
const _missMuted = Color(0xFF5B4A60);
const _missShadow = Color(0x1F783C8C);

class _MissYou extends StatefulWidget {
  const _MissYou({
    required this.name,
    required this.avatar,
    required this.deliver,
    required this.onLater,
    required this.onAnswer,
    required this.onReply,
  });
  final String name;
  final String? avatar;
  final DeliverFrame deliver;
  final VoidCallback onLater;
  final VoidCallback onAnswer;
  final ValueChanged<String> onReply;

  @override
  State<_MissYou> createState() => _MissYouState();
}

class _MissYouState extends State<_MissYou> with TickerProviderStateMixin {
  late final _spin = AnimationController(vsync: this, duration: const Duration(seconds: 10))..repeat();
  late final _breath = AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))
    ..repeat(reverse: true);

  static const quickReplies = ['在加班', '在路上', '跟朋友在外面'];

  @override
  void dispose() {
    _spin.dispose();
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.deliver;
    final opener = (d.opener?.trim().isNotEmpty ?? false) ? d.opener!.trim() : '在干嘛呢';
    final lines = _lines(d.text);
    final line = lines.isEmpty ? '想听听你今天怎么样' : lines.first;
    final questions = d.questions.where((q) => q.trim().isNotEmpty).take(2).toList();
    return Scaffold(
      backgroundColor: const Color(0xFFF3E9FF),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFFE9F1), Color(0xFFF3E9FF), Color(0xFFFFF6EE)],
            stops: [0, .45, 1],
          ),
        ),
        child: Stack(children: [
          const Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _MissGlows()))),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 12, 24, 36),
              child: Column(children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(children: [
                      const SizedBox(height: 82),
                      SizedBox.square(
                        dimension: 200,
                        child: Stack(clipBehavior: Clip.none, alignment: Alignment.center, children: [
                          Positioned(
                            left: -24,
                            top: -24,
                            right: -24,
                            bottom: -24,
                            child: BreathingGlow(
                              diameter: 248,
                              breath: _breath,
                              colors: const [Color(0x8CFFAACD), Color(0x40C8AAFF), Color(0x00FFFFFF)],
                              stops: const [0, .45, .7],
                            ),
                          ),
                          ConicOrb(
                            diameter: 188,
                            blur: 24,
                            opacity: .85,
                            spin: _spin,
                            colors: const [Color(0xFFFF9DB8), Color(0xFFC9A8FF), Color(0xFFFFC79A), Color(0xFFFFB3D1), Color(0xFFFF9DB8)],
                          ),
                          RepaintBoundary(
                            child: AnimatedBuilder(
                              animation: _breath,
                              builder: (_, child) => Transform.translate(
                                offset: Offset(0, -4 * Curves.easeInOut.transform(_breath.value)),
                                child: child,
                              ),
                              child: Container(
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(42),
                                  boxShadow: const [
                                    BoxShadow(color: Colors.white, spreadRadius: 4),
                                    BoxShadow(color: Color(0x47783C8C), blurRadius: 40, offset: Offset(0, 18)),
                                  ],
                                ),
                                child: AgentAvatar(path: widget.avatar, size: 136, radius: 42),
                              ),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            top: 18,
                            child: Container(
                              height: 36,
                              padding: const EdgeInsets.symmetric(horizontal: 12),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.only(
                                  topLeft: Radius.circular(18),
                                  topRight: Radius.circular(18),
                                  bottomRight: Radius.circular(18),
                                  bottomLeft: Radius.circular(6),
                                ),
                                boxShadow: [BoxShadow(color: Color(0x2E783C8C), blurRadius: 20, offset: Offset(0, 8))],
                              ),
                              child: Row(mainAxisSize: MainAxisSize.min, children: [
                                const PaIcon(PaIcons.heart, size: 14, color: Color(0xFFE0457A)),
                                const SizedBox(width: 4),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 110),
                                  child: Text(opener,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: _missInk)),
                                ),
                              ]),
                            ),
                          ),
                        ]),
                      ),
                      const SizedBox(height: 28),
                      Text(widget.name,
                          style: const TextStyle(fontSize: 28, height: 36 / 28, fontWeight: FontWeight.w600, color: _missInk)),
                      const SizedBox(height: 8),
                      Text(line,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 18, height: 26 / 18, color: _missMuted)),
                      if (questions.isNotEmpty) ...[
                        const SizedBox(height: 28),
                        Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                          for (final q in questions)
                            Container(
                              height: 36,
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.only(
                                  topLeft: Radius.circular(18),
                                  topRight: Radius.circular(18),
                                  bottomRight: Radius.circular(18),
                                  bottomLeft: Radius.circular(6),
                                ),
                                boxShadow: [
                                  BoxShadow(color: Color(0x0F783C8C), blurRadius: 2, offset: Offset(0, 1)),
                                  BoxShadow(color: _missShadow, blurRadius: 20, offset: Offset(0, 8)),
                                ],
                              ),
                              child: Center(
                                widthFactor: 1,
                                child: Text(q, style: const TextStyle(fontSize: 15, color: _missInk)),
                              ),
                            ),
                        ]),
                      ],
                    ]),
                  ),
                ),
                const SizedBox(height: 16),
                Row(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _CallAction(
                    icon: PaIcons.close,
                    label: '晚点说',
                    size: 68,
                    bg: const Color(0xD9FFFFFF),
                    fg: _missMuted,
                    labelColor: _missMuted,
                    shadow: const [BoxShadow(color: _missShadow, blurRadius: 20, offset: Offset(0, 8))],
                    onTap: widget.onLater,
                  ),
                  const SizedBox(width: 72),
                  _CallAction(
                    icon: PaIcons.phone,
                    label: '接',
                    size: 68,
                    bg: _missInk,
                    fg: Colors.white,
                    labelColor: _missInk,
                    shadow: const [BoxShadow(color: Color(0x4D2A1F2D), blurRadius: 26, offset: Offset(0, 12))],
                    onTap: widget.onAnswer,
                  ),
                ]),
                const SizedBox(height: 24),
                Wrap(alignment: WrapAlignment.center, spacing: 8, runSpacing: 8, children: [
                  for (final r in quickReplies)
                    Pressable(
                      onTap: () => widget.onReply(r),
                      child: Container(
                        height: 34,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          color: const Color(0xD9FFFFFF),
                          borderRadius: BorderRadius.circular(17),
                          boxShadow: const [BoxShadow(color: Color(0x14783C8C), blurRadius: 12, offset: Offset(0, 4))],
                        ),
                        child: Center(widthFactor: 1, child: Text(r, style: const TextStyle(fontSize: 14, color: _missInk))),
                      ),
                    ),
                ]),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class _MissGlows extends CustomPainter {
  const _MissGlows();

  @override
  void paint(Canvas canvas, Size size) {
    void glow(Offset c, double r, Color color) => canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)], stops: const [0, .7])
                .createShader(Rect.fromCircle(center: c, radius: r)),
        );
    glow(const Offset(80, 40), 226, const Color(0x80FFAACD));
    glow(Offset(size.width + 110 - 150, 220 + 150), 212, const Color(0x66BEAAFF));
  }

  @override
  bool shouldRepaint(_MissGlows old) => false;
}

/// Expanding ring: fade + scale driven straight from the controller.
class _RingPulse extends StatelessWidget {
  const _RingPulse({required this.ring, required this.phase, required this.child});
  final Animation<double> ring;
  final double phase;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final v = MappedAnimation(ring, (t) => Curves.easeOut.transform((t + phase) % 1));
    return FadeTransition(
      opacity: MappedAnimation(v, (x) => (1 - x).clamp(0, 1)),
      child: ScaleTransition(scale: MappedAnimation(v, (x) => 1 + .35 * x), child: child),
    );
  }
}
