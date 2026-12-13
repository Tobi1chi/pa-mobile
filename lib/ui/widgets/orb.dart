// Blurred conic-gradient orb (NewCall / NewMissYou).
//
// The design uses `conic-gradient(...)` + `filter: blur(28px)` spinning
// forever. Blurring every frame is the expensive part, so the blurred disc is
// rasterised once per (colours, size) and cached; each frame only rotates the
// cached image (a compositing transform, no repaint of the blur).

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

class _OrbKey {
  const _OrbKey(this.colors, this.size, this.blur);
  final List<Color> colors;
  final int size;
  final double blur;

  @override
  bool operator ==(Object other) =>
      other is _OrbKey && other.size == size && other.blur == blur && listEquals(other.colors, colors);

  @override
  int get hashCode => Object.hash(Object.hashAll(colors), size, blur);
}

final _cache = <_OrbKey, Future<ui.Image>>{};

/// Renders at logical-pixel resolution: the content is a heavy blur, so
/// upscaling it costs nothing visible and keeps the bitmap small.
Future<ui.Image> _render(_OrbKey key) async {
  final s = key.size.toDouble();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  final rect = Offset.zero & Size(s, s);
  canvas.saveLayer(rect, Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: key.blur, sigmaY: key.blur));
  canvas.drawRect(
    rect,
    Paint()
      ..shader = SweepGradient(
        colors: key.colors,
        transform: const GradientRotation(-math.pi / 2), // CSS conic starts at 12 o'clock
      ).createShader(rect),
  );
  canvas.restore();
  return rec.endRecording().toImage(key.size, key.size);
}

/// A circle of [diameter] showing a spinning, blurred conic gradient. The
/// gradient square is `diameter * (1 + 2 * overscan)` like the design's
/// `inset: -30%`.
class ConicOrb extends StatefulWidget {
  const ConicOrb({
    super.key,
    required this.diameter,
    required this.colors,
    required this.blur,
    required this.spin,
    this.overscan = .3,
    this.opacity = 1,
  });

  final double diameter;
  final List<Color> colors;
  final double blur;
  final Animation<double> spin;
  final double overscan;
  final double opacity;

  @override
  State<ConicOrb> createState() => _ConicOrbState();
}

class _ConicOrbState extends State<ConicOrb> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ConicOrb old) {
    super.didUpdateWidget(old);
    if (old.diameter != widget.diameter || old.blur != widget.blur || !listEquals(old.colors, widget.colors)) _load();
  }

  void _load() {
    final side = (widget.diameter * (1 + 2 * widget.overscan)).round();
    final key = _OrbKey(List.unmodifiable(widget.colors), side, widget.blur);
    final future = _cache.putIfAbsent(key, () => _render(key));
    unawaited(future.then((img) {
      if (mounted) setState(() => _image = img);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.diameter;
    final side = d * (1 + 2 * widget.overscan);
    final img = _image;
    Widget disc = img == null
        ? DecoratedBox(
            decoration: BoxDecoration(
              gradient: SweepGradient(colors: widget.colors, transform: const GradientRotation(-math.pi / 2)),
            ),
          )
        : RawImage(image: img, width: side, height: side, fit: BoxFit.fill, filterQuality: FilterQuality.medium);
    disc = OverflowBox(minWidth: side, maxWidth: side, minHeight: side, maxHeight: side, child: SizedBox.square(dimension: side, child: disc));
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: d,
        child: ClipOval(
          child: Opacity(
            opacity: widget.opacity,
            child: AnimatedBuilder(
              animation: widget.spin,
              builder: (_, child) => Transform.rotate(angle: widget.spin.value * math.pi * 2, child: child),
              child: disc,
            ),
          ),
        ),
      ),
    );
  }
}

/// Soft radial glow that slowly breathes (opacity + scale only, applied on
/// the render objects: no widget rebuild per frame).
class BreathingGlow extends StatelessWidget {
  const BreathingGlow({super.key, required this.diameter, required this.colors, required this.stops, required this.breath});
  final double diameter;
  final List<Color> colors;
  final List<double> stops;
  final Animation<double> breath;

  @override
  Widget build(BuildContext context) {
    final eased = MappedAnimation(breath, Curves.easeInOut.transform);
    return RepaintBoundary(
      child: FadeTransition(
        opacity: MappedAnimation(eased, (v) => .75 + .25 * v),
        child: ScaleTransition(
          scale: MappedAnimation(eased, (v) => .96 + .08 * v),
          child: SizedBox.square(
            dimension: diameter,
            child: DecoratedBox(
              decoration: BoxDecoration(shape: BoxShape.circle, gradient: RadialGradient(colors: colors, stops: stops, radius: .7071)),
              // ↑ CSS `radial-gradient(circle)` reaches the farthest corner.
            ),
          ),
        ),
      ),
    );
  }
}

/// A parent animation passed through [map]; drives transitions without
/// AnimatedBuilder rebuilds.
class MappedAnimation extends Animation<double> with AnimationWithParentMixin<double> {
  MappedAnimation(this.parent, this.map);
  @override
  final Animation<double> parent;
  final double Function(double) map;
  @override
  double get value => map(parent.value);
}
