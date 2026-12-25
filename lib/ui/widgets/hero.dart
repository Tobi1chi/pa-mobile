// The floating hero card (头图卡, §2) and the pixel cat that sits on it.

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'common.dart';

enum HeroTone { waiting, missed, offline }

class HeroCard extends StatelessWidget {
  const HeroCard({
    super.key,
    required this.tone,
    required this.tag,
    required this.tagIcon,
    this.tagTrailing,
    required this.title,
    this.subtitle,
    required this.actions,
    this.trailingAction,
    this.avatarPath,
    this.catMotion = CatMotion.float,
    this.onCollapse,
    this.onSwipeUp,
  });

  final HeroTone tone;
  final String tag;
  final PaIconData tagIcon;

  /// Sits next to the tag (the counter when several things wait).
  final Widget? tagTrailing;
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final Widget? trailingAction;
  final String? avatarPath;
  final CatMotion catMotion;

  /// Shows the bottom handle (36×4, 55% white); tap collapses.
  final VoidCallback? onCollapse;
  final VoidCallback? onSwipeUp;

  static const _gradients = {
    HeroTone.waiting: [Color(0xFF3E4BD0), Color(0xFF5A55E8), Color(0xFF7A66F5)],
    HeroTone.missed: [Color(0xFFB0457A), Color(0xFF9A4592), Color(0xFF7650C4)],
    HeroTone.offline: [Color(0xFF4A4B5A), Color(0xFF3A3B48), Color(0xFF2C2D38)],
  };

  static const waitingShadow = [
    BoxShadow(color: Color(0x24282878), blurRadius: 6, offset: Offset(0, 2)),
    BoxShadow(color: Color(0x7A4655D4), blurRadius: 44, spreadRadius: -8, offset: Offset(0, 22)),
    BoxShadow(color: Color(0x661E1E5A), blurRadius: 80, spreadRadius: -28, offset: Offset(0, 52)),
  ];

  @override
  Widget build(BuildContext context) {
    final (tagBg, tagFg) = switch (tone) {
      HeroTone.waiting => (const Color(0xFFFFE2B8), const Color(0xFF7A420C)),
      HeroTone.missed => (Colors.white, const Color(0xFF9B3E6C)),
      HeroTone.offline => (const Color(0x29FFFFFF), Colors.white),
    };
    final shadow = switch (tone) {
      HeroTone.waiting => waitingShadow,
      HeroTone.missed => const [BoxShadow(color: Color(0x4D963C82), blurRadius: 36, offset: Offset(0, 18))],
      HeroTone.offline => const [BoxShadow(color: Color(0x401E1E32), blurRadius: 36, offset: Offset(0, 18))],
    };
    final minHeight = tone == HeroTone.waiting ? 172.0 : 158.0;

    Widget card = Container(
      constraints: BoxConstraints(minHeight: minHeight),
      decoration: BoxDecoration(
        borderRadius: Pa.r28,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: _gradients[tone]!,
          stops: tone == HeroTone.missed ? const [0, .55, 1] : const [0, .6, 1],
        ),
        boxShadow: shadow,
      ),
      child: ClipRRect(
        borderRadius: Pa.r28,
        child: Stack(
          children: [
            // Inner top highlight + two glows, painted once.
            Positioned.fill(
              child: RepaintBoundary(child: CustomPaint(painter: _HeroGlowPainter(tone))),
            ),
            Positioned(
              right: 18,
              top: 16,
              child: PixelCat(
                path: avatarPath,
                motion: catMotion,
                grey: tone == HeroTone.offline,
                sleeping: tone == HeroTone.offline,
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(18, 18, 18, onCollapse != null ? 24 : 16),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: minHeight - (onCollapse != null ? 42 : 34)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 80),
                      child: Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
                        TagChip(tag, fg: tagFg, bg: tagBg, icon: tagIcon),
                        ?tagTrailing,
                      ]),
                    ),
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.only(right: 90),
                      child: Text(title, style: PaText.heroTitle.copyWith(color: Colors.white)),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2, right: 80),
                        child: Text(subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14, height: 20 / 14, color: Color(0xD1FFFFFF))),
                      ),
                    const SizedBox(height: 14),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(child: Wrap(spacing: 8, runSpacing: 8, children: actions)),
                        ?trailingAction,
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (onCollapse != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Center(
                  child: Semantics(
                    button: true,
                    label: '收起，上滑也可以',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onCollapse,
                      child: SizedBox(
                        width: 64,
                        height: 22,
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: const Color(0x8CFFFFFF),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (onSwipeUp != null) {
      card = GestureDetector(
        onVerticalDragEnd: (d) {
          if ((d.primaryVelocity ?? 0) < -200) onSwipeUp!();
        },
        child: card,
      );
    }
    return card;
  }
}

class _HeroGlowPainter extends CustomPainter {
  _HeroGlowPainter(this.tone);
  final HeroTone tone;

  @override
  void paint(Canvas canvas, Size size) {
    void glow(Color c, Offset center, double r) {
      final box = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(
          center, r, Paint()..shader = RadialGradient(colors: [c, c.withValues(alpha: 0)], stops: const [0, .7]).createShader(box));
    }

    final white = switch (tone) {
      HeroTone.waiting => const Color(0x47FFFFFF),
      HeroTone.missed => const Color(0x42FFFFFF),
      HeroTone.offline => const Color(0x29FFFFFF),
    };
    glow(white, Offset(size.width - 60, 40), 140);
    if (tone != HeroTone.offline) {
      glow(tone == HeroTone.waiting ? const Color(0x59FFBE96) : const Color(0x59FFC8AA), Offset(60, size.height + 0), 130);
    }
    if (tone == HeroTone.waiting) {
      // inset 0 1px 0 rgba(255,255,255,.28)
      canvas.drawRect(Rect.fromLTWH(0, 0, size.width, 1), Paint()..color = const Color(0x47FFFFFF));
    }
  }

  @override
  bool shouldRepaint(_HeroGlowPainter old) => old.tone != tone;
}

enum CatMotion { none, float, wave }

/// 68px pixel cat with a white ring, tilted 6°. [CatMotion.float] bobs (4s),
/// [CatMotion.wave] sways from the bottom (2.6s). Transforms only.
class PixelCat extends StatefulWidget {
  const PixelCat({super.key, this.path, this.size = 68, this.motion = CatMotion.float, this.grey = false, this.sleeping = false});
  final String? path;
  final double size;
  final CatMotion motion;
  final bool grey;
  final bool sleeping;

  @override
  State<PixelCat> createState() => _PixelCatState();
}

class _PixelCatState extends State<PixelCat> with SingleTickerProviderStateMixin {
  AnimationController? _c;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PixelCat old) {
    super.didUpdateWidget(old);
    if (old.motion != widget.motion) _sync();
  }

  void _sync() {
    final animate = (widget.motion != CatMotion.none || widget.sleeping) && !MediaQuery.disableAnimationsOf(context);
    if (!animate) {
      _c?.stop();
      return;
    }
    final period = widget.sleeping
        ? const Duration(milliseconds: 2400)
        : widget.motion == CatMotion.wave
            ? const Duration(milliseconds: 2600)
            : const Duration(seconds: 4);
    final c = _c ??= AnimationController(vsync: this, duration: period);
    c.duration = period;
    if (!c.isAnimating) c.repeat();
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    final image = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(s * .294),
        boxShadow: [
          BoxShadow(color: widget.grey ? const Color(0x99FFFFFF) : const Color(0xE6FFFFFF), spreadRadius: 3),
          const BoxShadow(color: Color(0x59141450), blurRadius: 24, offset: Offset(0, 12)),
        ],
      ),
      child: AgentAvatar(path: widget.path, size: s, radius: s * .294, grey: widget.grey),
    );
    final c = _c;
    Widget body;
    if (c == null || widget.motion == CatMotion.none) {
      body = Transform.rotate(angle: rad(6), child: image);
    } else {
      final still = image; // built once, only the transform animates
      body = AnimatedBuilder(
        animation: c,
        child: still,
        builder: (_, child) {
          final v = Curves.easeInOut.transform(c.value < .5 ? c.value * 2 : 2 - c.value * 2);
          if (widget.motion == CatMotion.wave) {
            return Transform.rotate(
              angle: rad(6 + 8 * math.sin(c.value * 2 * math.pi)),
              alignment: const Alignment(0, .8),
              child: child,
            );
          }
          return Transform.translate(
            offset: Offset(0, -4 * v),
            child: Transform.rotate(angle: rad(6 - 3 * v), child: child),
          );
        },
      );
    }
    if (widget.sleeping) {
      body = Stack(clipBehavior: Clip.none, children: [body, if (c != null) _Zzz(c)]);
    }
    return RepaintBoundary(child: SizedBox.square(dimension: s, child: body));
  }
}

class _Zzz extends StatelessWidget {
  const _Zzz(this.c);
  final AnimationController c;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: c,
        builder: (_, _) {
          Widget z(double phase, double size, double dx, double dy) {
            final p = (c.value + phase) % 1;
            return Positioned(
              right: dx - 4 * p,
              top: dy - 10 * p,
              child: Opacity(
                opacity: (1 - p).clamp(0, 1),
                child: Text('z', style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: const Color(0xFFD5D5DF))),
              ),
            );
          }

          return Stack(clipBehavior: Clip.none, children: [z(0, 14, -6, -8), z(.5, 11, -14, -18)]);
        },
      );
}
