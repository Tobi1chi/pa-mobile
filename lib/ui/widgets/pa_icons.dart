// Line icons from the 2026-12-10 artboards (24×24 viewBox, round caps).
//
// The designs use hand-drawn SVG strokes; Material icons drift from them, so the
// paths are copied verbatim and parsed once into [Path]s (cached per icon).

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// One icon: SVG path data plus rects/circles, in a 24×24 box.
@immutable
class PaIconData {
  const PaIconData(this.d, {this.stroke = 2, this.fill = false, this.rects = const [], this.circles = const []});

  /// SVG `d` strings.
  final List<String> d;

  /// (x, y, w, h, rx)
  final List<(double, double, double, double, double)> rects;

  /// (cx, cy, r)
  final List<(double, double, double)> circles;
  final double stroke;
  final bool fill;
}

abstract final class PaIcons {
  static const grid = PaIconData([], stroke: 1.8, rects: [
    (4, 4, 7, 7, 2.2), (13, 4, 7, 7, 2.2), (4, 13, 7, 7, 2.2), (13, 13, 7, 7, 2.2), //
  ]);
  static const clock = PaIconData(['M12 7v5l3 2'], stroke: 2.4, circles: [(12, 12, 9)]);
  static const clockThin = PaIconData(['M12 7.5V12l3 2'], circles: [(12, 12, 8.5)]);
  static const chevronDown = PaIconData(['m6 9 6 6 6-6'], stroke: 2.4);
  static const chevronRight = PaIconData(['m9 6 6 6-6 6']);
  static const back = PaIconData(['m15 6-6 6 6 6']);
  static const train = PaIconData(['M5 11h14M8 21l2-4M16 21l-2-4'], stroke: 2.6, rects: [(5, 3, 14, 14, 3)]);
  static const check = PaIconData(['m5 12 5 5 9-10'], stroke: 2.6);
  static const plus = PaIconData(['M12 5v14M5 12h14']);
  static const bell = PaIconData(['M6 8a6 6 0 1 1 12 0c0 7 3 8 3 8H3s3-1 3-8M10 20a2 2 0 0 0 4 0']);
  static const note = PaIconData(['M5 4h11l3 3v13H5z', 'M9 4v5h6']);
  static const wave = PaIconData(['M6 10v4M10 7v10M14 5v14M18 9v6'], stroke: 2.4);
  static const arrowUp = PaIconData(['M12 19V5M6 11l6-6 6 6'], stroke: 2.4);
  static const lock = PaIconData(['M8 11V8a4 4 0 0 1 8 0v3'], stroke: 2.4, rects: [(5, 11, 14, 10, 2)]);
  static const bolt = PaIconData(['M9 3h6l-1 6h4l-8 12 1-8H7z'], stroke: 1.9);
  static const camera = PaIconData(['M4 8h3l2-3h6l2 3h3v11H4z'], stroke: 1.9, circles: [(12, 13, 3.5)]);
  static const hangup = PaIconData(['M3 14c5-5 13-5 18 0l-2 3-4-1v-3a10 10 0 0 0-6 0v3l-4 1z'], stroke: 1.9);
  static const phone = PaIconData(
      ['M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2'],
      stroke: 1.9);
  static const heart = PaIconData([
    'M12 21s-7.5-4.6-9.6-9.2C.9 8.4 3 4.5 6.8 4.5c2.2 0 3.6 1.2 5.2 3 1.6-1.8 3-3 5.2-3 3.8 0 5.9 3.9 4.4 7.3C19.5 16.4 12 21 12 21z'
  ], fill: true);
  static const close = PaIconData(['M7 7l10 10M17 7 7 17']);
  static const battery = PaIconData(['M21 10.5v3M6.5 10v4M10 10v4'], rects: [(3, 7, 16, 10, 2.5)]);
  static const mic = PaIconData(['M5 11a7 7 0 0 0 14 0M12 18v3'], stroke: 1.9, rects: [(9, 3, 6, 11, 3)]);
  static const keyboard = PaIconData(['M6.5 10h.01M10 10h.01M13.5 10h.01M17 10h.01M8 14h8'],
      stroke: 1.9, rects: [(2.5, 6, 19, 12, 3)]);
  static const send = PaIconData(['M22 2 11 13M22 2l-7 20-4-9-9-4z'], stroke: 1.9);
  static const pencil = PaIconData(['M4 20h4L19 9l-4-4L4 16z']);
  static const bookmark = PaIconData(['M6 3h12v18l-6-4-6 4z'], stroke: 1.9);
  static const spark = PaIconData(['M12 3v3M12 18v3M3 12h3M18 12h3M6 6l2 2M16 16l2 2M6 18l2-2M16 8l2-2'], stroke: 1.9);
  static const board = PaIconData([], rects: [(4, 4, 7, 7, 2), (13, 4, 7, 7, 2), (4, 13, 7, 7, 2), (13, 13, 7, 7, 2)]);
  static const list = PaIconData(['M9 9h6M9 13h6M9 17h3'], rects: [(5, 4, 14, 16, 3)]);
  static const gear = PaIconData([
    'M12 2.5v3M12 18.5v3M4.2 6.2l2.1 2.1M17.7 15.7l2.1 2.1M2.5 12h3M18.5 12h3M4.2 17.8l2.1-2.1M17.7 8.3l2.1-2.1'
  ], circles: [(12, 12, 3)]);
  static const mail = PaIconData(['m3 7 9 6 9-6'], rects: [(3, 5, 18, 14, 2)]);
  static const calendar = PaIconData(['M4 10h16M9 3v4M15 3v4'], rects: [(4, 5, 16, 15, 3)]);
  static const moon = PaIconData(['M20 15A8 8 0 1 1 9 4a6.5 6.5 0 0 0 11 11z']);
  static const wifiOff = PaIconData(['M2 8.5a15 15 0 0 1 20 0M5 12a10 10 0 0 1 14 0M8.5 15.5a5 5 0 0 1 7 0M3 3l18 18'],
      stroke: 2.4);
  static const monitor = PaIconData(['M8 20h8M12 16v4'], stroke: 1.9, rects: [(3, 4, 18, 12, 2)]);
  static const speaker = PaIconData(['M4 9h4l5-4v14l-5-4H4z', 'M16.5 8.5a5 5 0 0 1 0 7M19 6a8.5 8.5 0 0 1 0 12']);
  static const palette = PaIconData([
    'M12 3a9 9 0 1 0 0 18c1.1 0 1.6-.8 1.6-1.6 0-1.1-.9-1.4-.9-2.3 0-.8.7-1.4 1.5-1.4H16a5 5 0 0 0 5-5c0-4.2-4-7.7-9-7.7z'
  ], circles: [(7.5, 11, 1), (10, 7, 1), (15, 7, 1)]);
  static const link = PaIconData(
      ['M10 14a4 4 0 0 0 5.6 0l3-3a4 4 0 0 0-5.6-5.6l-1 1', 'M14 10a4 4 0 0 0-5.6 0l-3 3a4 4 0 0 0 5.6 5.6l1-1']);
  static const puzzle = PaIconData([
    'M9 4h3v1.5a2 2 0 1 0 4 0V4h3v6h-1.5a2 2 0 1 0 0 4H19v6h-6v-1.5a2 2 0 1 0-4 0V20H4v-6h1.5a2 2 0 1 0 0-4H4V4z'
  ]);
  static const sparkle = PaIconData([
    'M12 3l1.8 4.6L18.5 9l-4.7 1.6L12 15.5l-1.8-4.9L5.5 9l4.7-1.4z',
    'M18 15l.8 2 2 .8-2 .8-.8 2-.8-2-2-.8 2-.8z'
  ]);
  static const info = PaIconData(['M12 11v5M12 8h.01'], circles: [(12, 12, 9)]);
  static const download = PaIconData(['M12 4v12M7 11l5 5 5-5', 'M4 18v1a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-1'], stroke: 2.2);
  static const upload = PaIconData(['M12 16V4M7 9l5-5 5 5', 'M4 16v3a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-3'], stroke: 2.2);
  static const play = PaIconData(['M7 4.5v15l13-7.5z'], fill: true);
  static const glasses = PaIconData(['M10.5 14h3M3.5 13l1.6-5h2M20.5 13l-1.6-5h-2'],
      stroke: 1.9, circles: [(7, 14, 3.5), (17, 14, 3.5)]);
  static const radar = PaIconData(['M12 12l5-5'], circles: [(12, 12, 9), (12, 12, 5)]);
  static const sync = PaIconData(
      ['M20 12a8 8 0 0 1-13.7 5.7L4 15.5M4 12a8 8 0 0 1 13.7-5.7L20 8.5', 'M20 4v4.5h-4.5M4 20v-4.5h4.5'],
      stroke: 2.2);
  static const search = PaIconData(['m20 20-3.5-3.5'], stroke: 2.2, circles: [(11, 11, 7)]);
  static const pin = PaIconData(['M12 21s-7-6.2-7-11.5a7 7 0 0 1 14 0C19 14.8 12 21 12 21z'], circles: [(12, 9.5, 2.5)]);
  static const walk = PaIconData(['M13 4a1.5 1.5 0 1 0 0-.01M9 20l2.5-5.5L14 17v4M7 12l3-3.5 3.5 1.5 2.5 3']);
  static const phoneDevice = PaIconData(['M11 18h2'], rects: [(7, 3, 10, 18, 2.5)]);
  static const hand = PaIconData([
    'M8 13V5.5a1.5 1.5 0 0 1 3 0V12',
    'M11 11V4a1.5 1.5 0 0 1 3 0v7',
    'M14 11V5.5a1.5 1.5 0 0 1 3 0V13',
    'M17 9.5a1.5 1.5 0 0 1 3 0V15a6 6 0 0 1-6 6h-1.5a6 6 0 0 1-4.6-2.2L4.4 14.6a1.5 1.5 0 0 1 2.3-1.9L8 14',
  ]);
  static const chat = PaIconData(['M4 5h16v11H9l-5 4z'], stroke: 2.2);
  static const rotate = PaIconData(['M8 3.5h5a4 4 0 0 1 4 4', 'm15 5.5 2 2 2-2'], stroke: 1.9, rects: [(3, 7, 18, 11, 2)]);
  static const pause = PaIconData(['M9 5v14M15 5v14'], stroke: 2.4);
  static const arrowUpBold = PaIconData(['M12 19V5M5 12l7-7 7 7'], stroke: 2.4);
  static const handBack = PaIconData(['M9 14 4 9l5-5', 'M4 9h11a5 5 0 0 1 0 10h-3'], stroke: 2.2);
  static const pointer = PaIconData(['M4 2l15 11-6.5 1.2L16 21l-3 1.4-3.3-6.6L4 20z'], fill: true);
  static const image = PaIconData(['m4 17 5-5 4 4 2-2 5 5', 'M15.5 8.5h.01'], rects: [(3, 4, 18, 16, 3)]);
  static const file = PaIconData(['M6 3h8l5 5v13H6z', 'M14 3v5h5']);
}

/// Paints a [PaIconData] in [color]. Cheap: paths are parsed once per icon.
class PaIcon extends StatelessWidget {
  const PaIcon(this.icon, {super.key, this.size = 20, this.color, this.strokeWidth});
  final PaIconData icon;
  final double size;
  final Color? color;
  final double? strokeWidth;

  @override
  Widget build(BuildContext context) {
    final c = color ?? IconTheme.of(context).color ?? const Color(0xFF15161E);
    final role = switch (icon) {
      PaIcons.arrowUp => 'send',
      PaIcons.plus => 'add',
      PaIcons.wave => 'voice',
      PaIcons.board || PaIcons.grid => 'board',
      PaIcons.gear => 'settings',
      _ => null,
    };
    final asset = role == null ? null : PaTokens.of(context).skin?.icons[role];
    final vector = CustomPaint(painter: _IconPainter(icon, c, strokeWidth ?? icon.stroke));
    return SizedBox.square(
      dimension: size,
      child: asset == null ? vector : Image.file(
        asset,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.none,
        errorBuilder: (_, _, _) => vector,
        excludeFromSemantics: true,
      ),
    );
  }
}

class _IconPainter extends CustomPainter {
  _IconPainter(this.icon, this.color, this.stroke);
  final PaIconData icon;
  final Color color;
  final double stroke;

  static final Expando<Path> _cache = Expando('paIconPath');

  static Path _pathFor(PaIconData icon) {
    final cached = _cache[icon];
    if (cached != null) return cached;
    final p = Path();
    for (final d in icon.d) {
      p.addPath(parseSvgPath(d), Offset.zero);
    }
    for (final (x, y, w, h, r) in icon.rects) {
      p.addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, w, h), Radius.circular(r)));
    }
    for (final (cx, cy, r) in icon.circles) {
      p.addOval(Rect.fromCircle(center: Offset(cx, cy), radius: r));
    }
    _cache[icon] = p;
    return p;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.scale(s);
    final paint = Paint()
      ..color = color
      ..isAntiAlias = true;
    if (icon.fill) {
      paint.style = PaintingStyle.fill;
    } else {
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
    }
    canvas.drawPath(_pathFor(icon), paint);
  }

  @override
  bool shouldRepaint(_IconPainter old) => old.icon != icon || old.color != color || old.stroke != stroke;
}

/// Minimal SVG path-data parser (M L H V C S Q T A Z, absolute and relative).
Path parseSvgPath(String d) {
  final path = Path();
  final tokens = RegExp(r'[MmLlHhVvCcSsQqTtAaZz]|-?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?').allMatches(d).map((m) => m[0]!).toList();
  var i = 0;
  var cmd = '';
  var x = 0.0, y = 0.0, sx = 0.0, sy = 0.0;
  double? cx2, cy2; // last control point (for S / T)
  var lastCmd = '';
  bool isCmd(String t) => RegExp(r'^[A-Za-z]$').hasMatch(t);
  double n() => double.parse(tokens[i++]);
  while (i < tokens.length) {
    if (isCmd(tokens[i])) {
      cmd = tokens[i++];
    } else if (cmd == 'M') {
      cmd = 'L';
    } else if (cmd == 'm') {
      cmd = 'l';
    }
    final rel = cmd == cmd.toLowerCase();
    final ox = rel ? x : 0.0, oy = rel ? y : 0.0;
    switch (cmd.toUpperCase()) {
      case 'M':
        x = ox + n();
        y = oy + n();
        sx = x;
        sy = y;
        path.moveTo(x, y);
        cx2 = null;
      case 'L':
        x = ox + n();
        y = oy + n();
        path.lineTo(x, y);
        cx2 = null;
      case 'H':
        x = (rel ? x : 0) + n();
        path.lineTo(x, y);
        cx2 = null;
      case 'V':
        y = (rel ? y : 0) + n();
        path.lineTo(x, y);
        cx2 = null;
      case 'C':
        final x1 = ox + n(), y1 = oy + n(), x2 = ox + n(), y2 = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, x2, y2, x, y);
        cx2 = x2;
        cy2 = y2;
      case 'S':
        final reflect = cx2 != null && 'CcSs'.contains(lastCmd);
        final x1 = reflect ? 2 * x - cx2 : x, y1 = reflect ? 2 * y - cy2! : y;
        final x2 = ox + n(), y2 = oy + n();
        x = ox + n();
        y = oy + n();
        path.cubicTo(x1, y1, x2, y2, x, y);
        cx2 = x2;
        cy2 = y2;
      case 'Q':
        final x1 = ox + n(), y1 = oy + n();
        x = ox + n();
        y = oy + n();
        path.quadraticBezierTo(x1, y1, x, y);
        cx2 = x1;
        cy2 = y1;
      case 'T':
        final reflect = cx2 != null && 'QqTt'.contains(lastCmd);
        final x1 = reflect ? 2 * x - cx2 : x, y1 = reflect ? 2 * y - cy2! : y;
        x = ox + n();
        y = oy + n();
        path.quadraticBezierTo(x1, y1, x, y);
        cx2 = x1;
        cy2 = y1;
      case 'A':
        final rx = n(), ry = n(), rot = n();
        // Flags may be packed ("0 0 1" or "001"): read them digit by digit.
        final large = _flag(tokens, i);
        i = large.$2;
        final sweep = _flag(tokens, i);
        i = sweep.$2;
        x = ox + n();
        y = oy + n();
        path.arcToPoint(Offset(x, y),
            radius: Radius.elliptical(rx, ry), rotation: rot, largeArc: large.$1, clockwise: sweep.$1);
        cx2 = null;
      case 'Z':
        path.close();
        x = sx;
        y = sy;
        cx2 = null;
    }
    lastCmd = cmd;
  }
  return path;
}

(bool, int) _flag(List<String> tokens, int i) {
  final t = tokens[i];
  if (t.length > 1 && (t.startsWith('0') || t.startsWith('1')) && !t.contains('.')) {
    // "01" packed: consume the first digit, leave the rest in place.
    tokens[i] = t.substring(1);
    return (t[0] == '1', i);
  }
  return (double.parse(t) != 0, i + 1);
}

/// Degrees → radians (shared by a few painters).
double rad(double deg) => deg * math.pi / 180;
