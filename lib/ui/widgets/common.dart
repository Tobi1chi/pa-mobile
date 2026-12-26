import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'pa_icons.dart';
import 'surface.dart';

export 'pa_icons.dart';
export 'surface.dart';

const catAsset = AssetImage('assets/images/cat.png');

/// Her avatar: the cached file from the host, else the pixel cat.
///
/// Decodes at display size (cacheWidth) — the host avatar and the bundled cat
/// are 1000px, and decoding them full size for a 44px circle wastes ~4 MB each.
class AgentAvatar extends StatelessWidget {
  const AgentAvatar({
    super.key,
    required this.path,
    this.size = 44,
    this.radius,
    this.grey = false,
    this.ring,
  });
  final String? path;
  final double size;
  final double? radius;
  final bool grey;

  /// White ring around the avatar (header: 2px).
  final double? ring;

  static ImageProvider provider(String? path, double size, double dpr) {
    final px = (size * dpr).round();
    final base = path != null ? FileImage(File(path)) as ImageProvider : catAsset;
    return ResizeImage(base, width: px, height: px, policy: ResizeImagePolicy.fit);
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final tokens = PaTokens.of(context);
    final avatar = tokens.skin?.components['avatar'];
    final r = BorderRadius.circular(avatar?.radius ?? radius ?? size / 2);
    Widget img = Image(
      image: provider(path, size, dpr),
      width: size,
      height: size,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.none, // pixel art stays crisp
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => Image(
        image: provider(null, size, dpr),
        width: size,
        height: size,
        filterQuality: FilterQuality.none,
      ),
    );
    if (grey) {
      img = ColorFiltered(
        colorFilter: const ColorFilter.matrix([
          0.36, 0.55, 0.11, 0, 12, //
          0.30, 0.61, 0.11, 0, 12,
          0.30, 0.55, 0.17, 0, 12,
          0, 0, 0, 1, 0,
        ]),
        child: img,
      );
    }
    if (avatar?.color case final color?) {
      img = ColoredBox(color: color, child: img);
    }
    Widget clipped = ClipRRect(borderRadius: r, child: img);
    if (avatar?.texture != null) {
      clipped = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: paSurface(tokens, 'avatar', color: Colors.transparent, radius: BorderRadius.zero),
        child: clipped,
      );
    }
    if (ring == null) return clipped;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: [
          BoxShadow(color: Colors.white, spreadRadius: ring!),
          const BoxShadow(color: Color(0x1F28285A), blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: clipped,
    );
  }
}

/// Short message that floats above the composer instead of covering it.
void showHint(ScaffoldMessengerState messenger, String text) => messenger
  ..removeCurrentSnackBar()
  ..showSnackBar(SnackBar(
    behavior: SnackBarBehavior.floating,
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 140),
    duration: const Duration(milliseconds: 2500),
    content: Text(text),
  ));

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

/// Three jumping dots (她在干嘛 / typing). One controller, transforms only.
class TypingDots extends StatefulWidget {
  const TypingDots({super.key, this.color, this.size = 4});
  final Color? color;
  final double size;
  @override
  State<TypingDots> createState() => _TypingDotsState();
}

class _TypingDotsState extends State<TypingDots> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animation = PaTokens.of(context).skin?.thinking;
    final period = animation == null ? const Duration(milliseconds: 1200)
        : Duration(milliseconds: animation.frames.length * animation.frameMs);
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = animation == null ? .4 : 0;
      _c.stop();
    } else if (!_c.isAnimating || _c.duration != period) {
      _c.duration = period;
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  // nhDot: 0%,80%,100% → opacity .25 at rest; 40% → 1 and lifted 2px.
  static double _phase(double t) {
    if (t < .4) return t / .4;
    if (t < .8) return 1 - (t - .4) / .4;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = PaTokens.of(context);
    final color = widget.color ?? tokens.brand;
    final s = widget.size;
    final animation = tokens.skin?.thinking;
    if (animation != null) {
      // Reuse each image widget between frame boundaries.
      final frames = [
        for (final file in animation.frames)
          Image.file(
            file,
            gaplessPlayback: true,
            excludeFromSemantics: true,
            filterQuality: FilterQuality.none,
            errorBuilder: (_, _, _) => CustomPaint(painter: _DotsPainter(_c, color, s)),
          ),
      ];
      return RepaintBoundary(
        child: SizedBox.square(
          dimension: s * 3 + 6,
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) => frames[(_c.value * frames.length).floor() % frames.length],
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: SizedBox(
        width: s * 3 + 6,
        height: s + 4,
        child: CustomPaint(painter: _DotsPainter(_c, color, s)),
      ),
    );
  }
}

class _DotsPainter extends CustomPainter {
  _DotsPainter(this.anim, this.color, this.s) : super(repaint: anim);
  final Animation<double> anim;
  final Color color;
  final double s;

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 3; i++) {
      final p = _TypingDotsState._phase((anim.value - i * .125) % 1);
      final paint = Paint()..color = color.withValues(alpha: color.a * (.25 + .75 * p));
      canvas.drawCircle(Offset(s / 2 + i * (s + 3), size.height - s / 2 - 2 * p), s / 2, paint);
    }
  }

  @override
  bool shouldRepaint(_DotsPainter old) => old.color != color || old.s != s;
}

/// Centered time label in the thread.
class CenterNote extends StatelessWidget {
  const CenterNote(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: TimeStamp(text));
}

/// Line-icon helper for places that still pass [PaIconData] through Material APIs.
Widget paIcon(PaIconData icon, {double size = 20, Color? color}) => PaIcon(icon, size: size, color: color);
