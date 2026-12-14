// Shared building blocks for the 「按旅程重画」 screens: backdrops, the two-line
// title, hero cards, setting rows, buttons, switches and chips.
//
// Performance notes: backdrops paint once into their own layer
// (RepaintBoundary + shouldRepaint on colours only); press feedback is a
// transform (no ink ripple / saveLayer); nothing here animates unless asked.

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'pa_icons.dart';

// ---------------------------------------------------------------------------
// Backdrop

/// Page background: vertical wash + two soft glows (§2 背景).
class PaBackdrop extends StatelessWidget {
  const PaBackdrop({super.key, this.page = 'default', this.variant = Backdrop.primary, required this.child});
  final String page;
  final Backdrop variant;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final backgrounds = t.skin?.backgrounds;
    final layer = backgrounds?[page] ?? backgrounds?['default'];
    final (gradient, glowA, glowB) = switch (variant) {
      Backdrop.primary => (t.pageGradient, t.glowA, t.glowB),
      Backdrop.offline => (t.offlineGradient, t.isDark ? const Color(0x14FFFFFF) : const Color(0x66B4B4C8), null),
      Backdrop.missed => (
          t.missedGradient,
          t.isDark ? const Color(0x33FF8CC0) : const Color(0x73FFAACD),
          t.isDark ? const Color(0x268C78FF) : const Color(0x66BEAAFF),
        ),
      Backdrop.plain => (null, null, null),
    };
    return ColoredBox(
      color: t.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (gradient != null)
            RepaintBoundary(
              child: CustomPaint(painter: _BackdropPainter(gradient, glowA, glowB)),
            ),
          if (layer != null && !(layer.hideOffline && variant == Backdrop.offline))
            RepaintBoundary(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  image: DecorationImage(
                    image: FileImage(layer.image),
                    opacity: layer.opacity,
                    fit: BoxFit.cover,
                    onError: _keepBase,
                  ),
                ),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

// A removed asset may still be referenced during the theme transition.
void _keepBase(Object error, StackTrace? stack) {}

/// Keep the existing geometry, padding and gestures. Only the painted surface changes.
Decoration paSurface(
  PaTokens t,
  String? role, {
  required Color color,
  required BorderRadius radius,
  List<BoxShadow>? shadow,
  BoxBorder? border,
}) {
  final base = BoxDecoration(color: color, borderRadius: radius, boxShadow: shadow, border: border);
  final surface = t.skin?.components[role];
  if (surface == null) return base;
  final file = surface.texture;
  final slice = surface.centerSlice;
  final styled = base.copyWith(
    color: role == 'avatar' ? null : surface.color,
    // The image defines the corner shape unless an explicit radius is set.
    borderRadius: surface.radius != null ? BorderRadius.circular(surface.radius!)
        : slice != null ? BorderRadius.zero : radius,
    image: file == null ? null : DecorationImage(
      image: FileImage(file),
      fit: slice == null ? BoxFit.cover : BoxFit.fill,
      centerSlice: slice,
      filterQuality: FilterQuality.none,
      onError: _keepBase,
    ),
  );
  if (slice == null || file == null) return styled;
  final source = surface.sourceSize;
  if (source == null || slice.width <= 0 || slice.height <= 0) return base;
  return _NinePatch(styled, base, Size(source.width - slice.width, source.height - slice.height));
}

/// Intrinsic-width bubbles don't know the final bounds until paint. If there is
/// no room for all four fixed corners, skip the image rather than squeezing it.
class _NinePatch extends Decoration {
  const _NinePatch(this.style, this.base, this.fixed);
  final BoxDecoration style;
  final BoxDecoration base;
  final Size fixed;

  @override
  EdgeInsetsGeometry get padding => base.padding;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) => _PatchPainter(this, onChanged);
}

class _PatchPainter extends BoxPainter {
  _PatchPainter(this.patch, VoidCallback? callback) : super(callback);
  final _NinePatch patch;
  BoxPainter? _base;
  BoxPainter? _style;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    final fits = size.width > patch.fixed.width && size.height > patch.fixed.height;
    final painter = fits
        ? (_style ??= patch.style.createBoxPainter(onChanged))
        : (_base ??= patch.base.createBoxPainter(onChanged));
    painter.paint(canvas, offset, configuration);
  }

  @override
  void dispose() {
    _base?.dispose();
    _style?.dispose();
    super.dispose();
  }
}

class PaComposerSurface extends StatelessWidget {
  const PaComposerSurface({super.key, required this.child, this.padding = const EdgeInsets.fromLTRB(12, 14, 10, 10)});
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      padding: padding,
      decoration: paSurface(t, 'input', color: t.card, radius: Pa.r28, shadow: t.inputShadow),
      child: child,
    );
  }
}

class _BackdropPainter extends CustomPainter {
  _BackdropPainter(this.gradient, this.glowA, this.glowB);
  final LinearGradient gradient;
  final Color? glowA;
  final Color? glowB;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(rect, Paint()..shader = gradient.createShader(rect));
    void glow(Color? c, Offset center, double r) {
      if (c == null) return;
      final g = RadialGradient(colors: [c, c.withValues(alpha: 0)]);
      final box = Rect.fromCircle(center: center, radius: r);
      canvas.drawCircle(center, r, Paint()..shader = g.createShader(box));
    }

    glow(glowA, const Offset(70, 30), 170);
    glow(glowB, Offset(size.width - 30, 180), 160);
  }

  @override
  bool shouldRepaint(_BackdropPainter old) =>
      old.gradient != gradient || old.glowA != glowA || old.glowB != glowB;
}

// ---------------------------------------------------------------------------
// Titles

/// Big two-line heading: 30/38 · 600, second line in [Pa.title2].
class BigTitle extends StatelessWidget {
  const BigTitle(this.line1, this.line2, {super.key, this.line2Color, this.trailing});
  final String line1;
  final String? line2;
  final Color? line2Color;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(line1, style: PaText.title.copyWith(color: t.ink)),
        if (line2 != null)
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            layoutBuilder: (cur, prev) => Stack(alignment: Alignment.topLeft, children: [...prev, ?cur]),
            child: Text(line2!, key: ValueKey(line2), style: PaText.title.copyWith(color: line2Color ?? t.title2)),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: trailing == null
          ? SizedBox(width: double.infinity, child: text)
          : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(child: text), trailing!]),
    );
  }
}

/// Small section heading above a group ("记忆库", "她能做什么").
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
      child: Row(
        children: [
          Expanded(child: Text(text, style: PaText.caption.copyWith(color: t.muted, fontWeight: FontWeight.w500))),
          ?trailing,
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Scaffolds

/// 一级页 / 设置子页: back button, two-line title, scrolling body on the
/// purple backdrop. [children] are laid out with 14px gaps like the designs.
class PaSubPage extends StatelessWidget {
  const PaSubPage({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleColor,
    required this.children,
    this.trailing,
    this.titleTrailing,
    this.bottom,
    this.onBack,
    this.variant = Backdrop.primary,
    this.page = 'settings',
    this.gap = 14,
  });

  final String title;
  final String? subtitle;
  final Color? subtitleColor;
  final List<Widget> children;
  final Widget? trailing;
  final Widget? titleTrailing;
  final Widget? bottom;
  final VoidCallback? onBack;
  final Backdrop variant;
  final String page;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: PaBackdrop(
        page: page,
        variant: variant,
        child: SafeArea(
          bottom: bottom == null,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    children: [
                      RoundButton(
                        icon: PaIcons.back,
                        label: '返回',
                        onTap: onBack ?? () => Navigator.maybePop(context),
                      ),
                      const Spacer(),
                      ?trailing,
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(16, 14, 16, bottom == null ? 24 : 16),
                  children: [
                    BigTitle(title, subtitle, line2Color: subtitleColor, trailing: titleTrailing),
                    for (final c in children) ...[SizedBox(height: gap), c],
                  ],
                ),
              ),
              if (bottom != null)
                SafeArea(top: false, child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 16), child: bottom)),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Press feedback

/// Scales its child to .97 while pressed. Replaces ink ripples (no saveLayer,
/// no shader warm-up) and keeps a ≥44px hit area via [minSize].
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress, this.semanticLabel, this.scale = .97, this.largeTarget = false});
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semanticLabel;
  final double scale;
  /// Give small controls room for a finger without stretching their artwork.
  final bool largeTarget;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false;

  void _set(bool v) {
    if (_down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => _set(true) : null,
        onTapUp: enabled ? (_) => _set(false) : null,
        onTapCancel: enabled ? () => _set(false) : null,
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: AnimatedScale(
          scale: _down ? widget.scale : 1,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
          child: widget.largeTarget
              ? ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
                  child: Center(widthFactor: 1, heightFactor: 1, child: widget.child),
                )
              : widget.child,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Buttons

enum BtnKind {
  /// Ink fill, white text (主按钮).
  primary,

  /// #F0F0F5 fill (次按钮).
  secondary,

  /// White with a hairline border (composer shortcuts).
  outline,

  /// Indigo text, lavender border (快捷回答).
  quick,

  /// White fill on a coloured hero card.
  heroPrimary,

  /// 16% white on a coloured hero card.
  heroSecondary,

  /// Plain text link.
  text,
}

/// Fully rounded button. Labels are what she'd hear ("票先别买，开完会再说").
class PaButton extends StatelessWidget {
  const PaButton(
    this.label, {
    super.key,
    this.onTap,
    this.kind = BtnKind.secondary,
    this.height = 44,
    this.fontSize = 14,
    this.icon,
    this.iconTrailing,
    this.expand = false,
    this.fg,
    this.bg,
    this.shadow = false,
    this.busy = false,
    this.padding,
    this.largeTarget = false,
  });

  final String label;
  final VoidCallback? onTap;
  final BtnKind kind;
  final double height;
  final double fontSize;
  final PaIconData? icon;
  final PaIconData? iconTrailing;
  final bool expand;
  final Color? fg;
  final Color? bg;
  final bool shadow;
  final bool busy;
  final double? padding;
  final bool largeTarget;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final (Color bgc, Color fgc, BoxBorder? border, FontWeight weight) = switch (kind) {
      BtnKind.primary => (t.ink, t.onInk, null, FontWeight.w600),
      BtnKind.secondary => (t.fill, t.ink, null, FontWeight.w500),
      BtnKind.outline => (t.card, t.text2, Border.all(color: t.hairline), FontWeight.w400),
      BtnKind.quick => (
          t.isDark ? t.card : const Color(0xB3FFFFFF),
          t.accent,
          Border.all(color: t.chipBorder),
          FontWeight.w400,
        ),
      BtnKind.heroPrimary => (Colors.white, Pa.indigo, null, FontWeight.w600),
      BtnKind.heroSecondary => (const Color(0x29FFFFFF), Colors.white, null, FontWeight.w500),
      BtnKind.text => (Colors.transparent, t.accent, null, FontWeight.w500),
    };
    final primary = kind == BtnKind.primary && bg == null && fg == null;
    final tint = primary ? t.skin?.components['button.primary']?.color : null;
    final color = tint == null ? (fg ?? fgc) : legibleOn(tint, fgc);
    final enabled = onTap != null && !busy;
    final pad = padding ?? (kind == BtnKind.text ? 4 : (height >= 48 ? 22 : 14));
    final content = Row(
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy) ...[
          SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2, color: color)),
          const SizedBox(width: 8),
        ] else if (icon != null) ...[
          PaIcon(icon!, size: fontSize + 1, color: color),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: fontSize, fontWeight: weight, color: color, height: 1.2),
          ),
        ),
        if (iconTrailing != null) ...[const SizedBox(width: 4), PaIcon(iconTrailing!, size: fontSize, color: color)],
      ],
    );
    return Pressable(
      onTap: enabled ? onTap : null,
      largeTarget: largeTarget,
      child: Opacity(
        opacity: onTap == null ? .45 : 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: height, minWidth: height),
          child: Container(
            height: height,
            padding: EdgeInsets.symmetric(horizontal: pad),
            decoration: paSurface(
              t, primary ? 'button.primary' : null,
              color: bg ?? bgc,
              radius: BorderRadius.circular(height / 2),
              border: border,
              shadow: shadow ? Pa.buttonShadow : null,
            ),
            child: content,
          ),
        ),
      ),
    );
  }
}

/// 44px round icon button (header grid, back, composer voice).
class RoundButton extends StatelessWidget {
  const RoundButton({
    super.key,
    required this.icon,
    required this.label,
    this.onTap,
    this.size = 44,
    this.iconSize = 20,
    this.bg,
    this.fg,
    this.shadow,
    this.border,
    this.largeTarget = false,
  });

  final PaIconData icon;
  final String label;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color? bg;
  final Color? fg;
  final List<BoxShadow>? shadow;
  final BoxBorder? border;
  final bool largeTarget;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Pressable(
      onTap: onTap,
      semanticLabel: label,
      largeTarget: largeTarget,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg ?? (t.isDark ? t.card : Colors.white),
          shape: BoxShape.circle,
          border: border,
          boxShadow: shadow ?? (bg == null ? (t.isDark ? null : Pa.headerButtonShadow) : null),
        ),
        child: PaIcon(icon, size: iconSize, color: fg ?? t.ink),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Cards & rows

/// White card: radius 22, the standard card shadow.
class PaCard extends StatelessWidget {
  const PaCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.radius = 22, this.border, this.color, this.shadow});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final BoxBorder? border;
  final Color? color;
  final List<BoxShadow>? shadow;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      padding: padding,
      decoration: paSurface(
        t, color == null && border == null ? 'card' : null,
        color: color ?? t.card,
        radius: BorderRadius.circular(radius),
        shadow: shadow ?? t.cardShadow,
        border: border,
      ),
      child: child,
    );
  }
}

/// Coloured circle with a line icon (36 or 32).
class IconDisc extends StatelessWidget {
  const IconDisc(this.icon, {super.key, required this.fg, required this.bg, this.size = 36, this.iconSize});
  final PaIconData icon;
  final Color fg;
  final Color bg;
  final double size;
  final double? iconSize;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
        child: PaIcon(icon, size: iconSize ?? size * .5, color: fg),
      );
}

/// Palette for icon discs on setting rows (from the artboards).
abstract final class Disc {
  static const purple = (Color(0xFF7240D6), Color(0xFFF1E8FF));
  static const orange = (Color(0xFFC2531F), Color(0xFFFFEDE3));
  static const pink = (Color(0xFFB0457A), Color(0xFFFCE8F1));
  static const green = (Color(0xFF1B7A43), Color(0xFFE2F5E9));
  static const indigo = (Color(0xFF3E4BD0), Color(0xFFE8EAFF));
  static const grey = (Color(0xFF4A4B5A), Color(0xFFF0F0F5));
  static const red = (Color(0xFFC23A2B), Color(0xFFFDE7E4));
  static const amber = (Color(0xFF8A4B00), Color(0xFFFFE9CC));
  static const dark = (Color(0xFFFFFFFF), Color(0xFF15161E));
}

/// Card holding rows separated by hairlines (padding 4/16).
class RowGroup extends StatelessWidget {
  const RowGroup({super.key, required this.children, this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 4)});
  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return PaCard(
      padding: padding,
      child: Column(
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: t.divider),
            children[i],
          ],
        ],
      ),
    );
  }
}

/// Setting / entry row: [disc] · title (+sub) · value · ›.
class PaRow extends StatelessWidget {
  const PaRow({
    super.key,
    required this.title,
    this.subtitle,
    this.value,
    this.disc,
    this.leading,
    this.trailing,
    this.onTap,
    this.chevron,
    this.minHeight = 56,
    this.titleStyle,
    this.valueColor,
  });

  final String title;
  final String? subtitle;
  final String? value;
  final (PaIconData, (Color, Color))? disc;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool? chevron;
  final double minHeight;
  final TextStyle? titleStyle;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final showChevron = chevron ?? onTap != null;
    final row = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            if (disc != null) ...[
              IconDisc(disc!.$1, fg: disc!.$2.$1, bg: disc!.$2.$2),
              const SizedBox(width: 12),
            ] else if (leading != null) ...[
              leading!,
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(title, style: titleStyle ?? PaText.body.copyWith(color: t.ink)),
                  if (subtitle != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Text(subtitle!, style: PaText.caption.copyWith(color: t.muted)),
                    ),
                ],
              ),
            ),
            if (value != null) ...[
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: Text(value!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: valueColor ?? t.muted)),
              ),
            ],
            if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            if (showChevron) ...[
              const SizedBox(width: 4),
              PaIcon(PaIcons.chevronRight, size: 16, color: Pa.chevron),
            ],
          ],
        ),
      ),
    );
    return onTap == null ? row : Pressable(onTap: onTap, scale: .985, child: row);
  }
}

/// 48×28 switch: ink when on, #E2E2EA when off (§3.11).
class PaSwitch extends StatelessWidget {
  const PaSwitch({super.key, required this.value, this.onChanged, this.label});
  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Semantics(
      toggled: value,
      label: label,
      enabled: onChanged != null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged!(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Opacity(
            opacity: onChanged == null ? .45 : 1,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              width: 48,
              height: 28,
              padding: const EdgeInsets.all(3),
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: value ? t.ink : (t.isDark ? t.fill : const Color(0xFFE2E2EA)),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: t.isDark && value ? t.bg : Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: value ? null : const [BoxShadow(color: Color(0x26000000), blurRadius: 3, offset: Offset(0, 1))],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Grey-track segmented control; the selected cell is white and lifted.
class Segmented extends StatelessWidget {
  const Segmented({super.key, required this.options, required this.selected, required this.onSelect, this.label});
  final List<String> options;
  final int selected;
  final ValueChanged<int>? onSelect;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Semantics(
      label: label,
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: t.fill, borderRadius: BorderRadius.circular(14)),
        child: Row(
          children: [
            for (var i = 0; i < options.length; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: Semantics(
                  selected: i == selected,
                  button: true,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onSelect == null ? null : () => onSelect!(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      constraints: const BoxConstraints(minHeight: 34),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      decoration: BoxDecoration(
                        color: i == selected ? t.card : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: i == selected
                            ? const [BoxShadow(color: Color(0x1F141428), blurRadius: 3, offset: Offset(0, 1))]
                            : null,
                      ),
                      child: Text(
                        options[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: i == selected ? FontWeight.w600 : FontWeight.w400,
                          color: i == selected ? t.ink : t.muted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Small rounded tag ("3 档 · 等你", "人 48").
class TagChip extends StatelessWidget {
  const TagChip(this.text, {super.key, required this.fg, required this.bg, this.icon, this.height = 24, this.fontSize = 12});
  final String text;
  final Color fg;
  final Color bg;
  final PaIconData? icon;
  final double height;
  final double fontSize;

  factory TagChip.tier(Tier tier, String state, {Key? key}) =>
      TagChip(tier.level < 0 ? '${tier.label} · $state' : '${tier.level} 档 · $state', key: key, fg: tier.fg, bg: tier.bg);

  @override
  Widget build(BuildContext context) => Container(
        height: height,
        padding: EdgeInsets.symmetric(horizontal: height * .42),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(height / 2)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[PaIcon(icon!, size: fontSize, color: fg), const SizedBox(width: 5)],
            Text(text, style: TextStyle(fontSize: fontSize, height: 1.2, fontWeight: FontWeight.w600, color: fg)),
          ],
        ),
      );
}

/// Centered receipt pill in the thread ("你同意了，邮件已发出").
class ReceiptPill extends StatelessWidget {
  const ReceiptPill(this.text, {super.key, this.positive = false, this.icon});
  final String text;
  final bool positive;
  final PaIconData? icon;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final fg = positive ? t.greenText : t.text2;
    final ic = icon ?? (positive ? PaIcons.check : null);
    return Center(
      child: Container(
        constraints: const BoxConstraints(minHeight: 28),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: positive ? t.greenSoft : t.ink.withValues(alpha: .06),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (ic != null) ...[PaIcon(ic, size: 14, color: fg), const SizedBox(width: 6)],
            Flexible(
              child: Text(text,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, height: 18 / 13, fontWeight: FontWeight.w500, color: fg)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Centered time stamp in the thread ("今天 7:41").
class TimeStamp extends StatelessWidget {
  const TimeStamp(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Center(
      child: Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(color: t.ink.withValues(alpha: .05), borderRadius: BorderRadius.circular(12)),
        child: Center(widthFactor: 1, child: Text(text, style: PaText.label.copyWith(color: t.muted))),
      ),
    );
  }
}

/// White pill with checkbox-ish state used by permission & capability grids.
class OnOffTile extends StatelessWidget {
  const OnOffTile({super.key, required this.icon, required this.label, required this.on, this.onTap});
  final PaIconData icon;
  final String label;
  final bool on;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final fg = on ? t.onInk : t.ink;
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        constraints: const BoxConstraints(minHeight: 76),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: on ? t.ink : t.card,
          borderRadius: BorderRadius.circular(18),
          boxShadow: on ? null : t.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                PaIcon(icon, size: 20, color: fg),
                const Spacer(),
                PaIcon(on ? PaIcons.check : PaIcons.close, size: 16, color: on ? fg : t.muted),
              ],
            ),
            const SizedBox(height: 10),
            Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: fg)),
          ],
        ),
      ),
    );
  }
}
