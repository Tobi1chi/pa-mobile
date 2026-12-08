import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Her avatar: cached file from the host, or a neutral placeholder.
class AgentAvatar extends StatelessWidget {
  const AgentAvatar({super.key, required this.path, this.size = 44, this.radius, this.grey = false});
  final String? path;
  final double size;
  final double? radius;
  final bool grey;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius ?? size / 2);
    Widget img = path != null
        ? Image.file(
            File(path!),
            width: size,
            height: size,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.none, // pixel-art avatars stay crisp
            errorBuilder: (_, _, _) => _placeholder(),
          )
        : _placeholder();
    if (grey) {
      img = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          0.33, 0.59, 0.11, 0, 10, //
          0.33, 0.59, 0.11, 0, 10,
          0.33, 0.59, 0.11, 0, 10,
          0, 0, 0, 1, 0,
        ]),
        child: img,
      );
    }
    return ClipRRect(borderRadius: r, child: SizedBox(width: size, height: size, child: img));
  }

  Widget _placeholder() => Container(
        width: size,
        height: size,
        color: Pa.indigoSoft,
        alignment: Alignment.center,
        child: Icon(Icons.pets_rounded, size: size * .5, color: Pa.indigo),
      );
}

class SheetHandle extends StatelessWidget {
  const SheetHandle({super.key});
  @override
  Widget build(BuildContext context) => Center(
        child: Container(
          width: 36,
          height: 5,
          margin: const EdgeInsets.only(top: 10, bottom: 6),
          decoration: BoxDecoration(color: Pa.handle, borderRadius: BorderRadius.circular(3)),
        ),
      );
}

/// White rounded card with the soft design shadow.
class PaCard extends StatelessWidget {
  const PaCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.radius = 22, this.border});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final BoxBorder? border;
  @override
  Widget build(BuildContext context) => Container(
        padding: padding,
        decoration: BoxDecoration(
          color: Pa.card,
          borderRadius: BorderRadius.circular(radius),
          boxShadow: Pa.cardShadow,
          border: border,
        ),
        child: child,
      );
}

enum PillKind { dark, light, outline }

/// Rounded pill button used across the designs.
class Pill extends StatelessWidget {
  const Pill({
    super.key,
    required this.label,
    this.onTap,
    this.kind = PillKind.light,
    this.height = 40,
    this.fontSize = 14,
    this.expand = false,
    this.icon,
    this.danger = false,
  });
  final String label;
  final VoidCallback? onTap;
  final PillKind kind;
  final double height;
  final double fontSize;
  final bool expand;
  final IconData? icon;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    final (bg, fg, side) = switch (kind) {
      PillKind.dark => (Pa.ink, Colors.white, BorderSide.none),
      PillKind.light => (Pa.fill, danger ? Pa.danger : Pa.ink, BorderSide.none),
      PillKind.outline => (const Color(0xB3FFFFFF), danger ? Pa.danger : Pa.indigo, const BorderSide(color: Pa.chipBorder)),
    };
    return Opacity(
      opacity: enabled ? 1 : .45,
      child: Material(
        color: bg,
        shape: StadiumBorder(side: side),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: 6)],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: fontSize,
                      fontWeight: kind == PillKind.dark ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Round 44px icon button (header ⋯, back, composer +).
class RoundIconButton extends StatelessWidget {
  const RoundIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    required this.label,
    this.bg = Pa.card,
    this.fg = Pa.ink,
    this.size = 44,
    this.shadow = true,
  });
  final IconData icon;
  final VoidCallback? onTap;
  final String label;
  final Color bg;
  final Color fg;
  final double size;
  final bool shadow;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: label,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: shadow
                ? const [
                    BoxShadow(color: Color(0x0D141428), blurRadius: 2, offset: Offset(0, 1)),
                    BoxShadow(color: Color(0x1428285A), blurRadius: 16, offset: Offset(0, 6)),
                  ]
                : null,
          ),
          child: Material(
            color: bg,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(onTap: onTap, child: Icon(icon, size: 20, color: fg)),
          ),
        ),
      );
}

/// Three pulsing dots (typing / she's busy).
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, this.color = Pa.dot, this.size = 3});
  final Color color;
  final double size;
  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))
    ..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: EdgeInsets.only(right: i < 2 ? widget.size * .7 : 0),
                child: Opacity(
                  opacity: _dotOpacity((_c.value - i * .125) % 1),
                  child: Container(
                    width: widget.size,
                    height: widget.size,
                    decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
                  ),
                ),
              ),
          ],
        ),
      );

  // 0%,80%,100% → .25; 40% → 1 (nhDot keyframes)
  double _dotOpacity(double t) {
    if (t < .4) return .25 + (t / .4) * .75;
    if (t < .8) return 1 - ((t - .4) / .4) * .75;
    return .25;
  }
}

/// Centered small grey label ("今天 7:41", "9:48 之后连不上").
class CenterNote extends StatelessWidget {
  const CenterNote(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Center(child: Text(text, style: const TextStyle(fontSize: 12, color: Pa.time))),
      );
}
