// 外观 (NewSetLook), 声音 (NewSetSound), 扩展 (NewSetExt) and OpenRayneo
// (NewSetRayneo).

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../net/openrayneo.dart';
import '../util/uuid.dart';
import 'app.dart';
import 'material_pack.dart';
import 'menu_sheet.dart';
import 'pa_selectors.dart';
import 'theme.dart';
import 'widgets/common.dart';

const _settings = MethodChannel('dev.paopen.pa_mobile/settings');

void _toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

// ---------------------------------------------------------------------------
// 外观

/// Preset avatars: the pixel cat and two hue-rotated variants (degrees).
const _avatarHues = [0.0, 115.0, 285.0];
const _accentSwatches = [
  ('靛蓝', Color(0xFF4655D4)),
  ('莓粉', Color(0xFFC2538A)),
  ('青绿', Color(0xFF1F9D63)),
  ('橘', Color(0xFFE07B2A)),
  ('石墨', Color(0xFF4A4B5A)),
];

/// CSS `hue-rotate()` as a colour matrix.
List<double> hueRotate(double degrees) {
  final a = rad(degrees);
  final c = math.cos(a), s = math.sin(a);
  return [
    .213 + c * .787 - s * .213, .715 - c * .715 - s * .715, .072 - c * .072 + s * .928, 0, 0,
    .213 - c * .213 + s * .143, .715 + c * .285 + s * .140, .072 - c * .072 - s * .283, 0, 0,
    .213 - c * .213 - s * .787, .715 - c * .715 + s * .715, .072 + c * .928 + s * .072, 0, 0,
    0, 0, 0, 1, 0,
  ];
}

class AppearanceScreen extends StatefulWidget {
  const AppearanceScreen({super.key});

  @override
  State<AppearanceScreen> createState() => _AppearanceScreenState();
}

class _AppearanceScreenState extends State<AppearanceScreen> {
  late final _c = PaScope.read(context);
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (_c.pairing?.remote != null && _c.isOnline) _perform(_c.syncMobileIdentity, feedback: false);
  }

  bool get _canSync => _c.pairing?.remote != null && _c.isOnline && !_busy;

  Future<void> _perform(Future<void> Function() op, {bool feedback = true}) async {
    setState(() => _busy = true);
    try {
      await op();
    } on Exception catch (e) {
      if (mounted && feedback) _toast(context, e is FormatException ? e.message : '电脑暂时存不了，稍后再试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _needsHost() => _toast(context, _c.pairing?.remote == null ? '改头像和名字要用 PA Remote 配对' : '连上电脑才能改');

  Future<void> _editName(String current) async {
    if (!_canSync) return _needsHost();
    final text = TextEditingController(text: current);
    final t = PaTokens.of(context);
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('她叫什么', style: PaText.name.copyWith(color: t.ink)),
        content: TextField(controller: text, autofocus: true, maxLength: 40),
        actions: [
          PaButton('取消', kind: BtnKind.text, fg: t.muted, onTap: () => Navigator.pop(ctx, false)),
          PaButton('保存', kind: BtnKind.text, fg: t.ink, onTap: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    final name = text.text.trim();
    text.dispose();
    if (mounted && save == true && name.isNotEmpty && name != current) {
      await _perform(() => _c.syncMobileIdentity(name: name));
    }
  }

  Future<void> _upload() async {
    if (!_canSync) return _needsHost();
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['png', 'gif', 'jpg', 'jpeg']);
    final path = files.firstOrNull?.path;
    if (path == null || !mounted) return;
    await _perform(() async {
      final file = File(path);
      if (await file.length() > 2 * 1024 * 1024) throw const FormatException('图片不能超过 2 MB');
      await _c.syncMobileIdentity(image: await file.readAsBytes());
      await _c.setUiPreference('avatarPreset', null);
    });
  }

  Future<void> _preset(int i) async {
    if (!_canSync) return _needsHost();
    await _perform(() async {
      final data = await rootBundle.load(catAsset.assetName);
      final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
      final src = (await codec.getNextFrame()).image;
      final rec = ui.PictureRecorder();
      Canvas(rec).drawImage(src, Offset.zero, Paint()..colorFilter = ColorFilter.matrix(hueRotate(_avatarHues[i])));
      final img = await rec.endRecording().toImage(src.width, src.height);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      src.dispose();
      img.dispose();
      await _c.syncMobileIdentity(image: png!.buffer.asUint8List());
      await _c.setUiPreference('avatarPreset', '$i');
    });
  }

  @override
  Widget build(BuildContext context) {
    return PaSelector<(PaAppearance, String, String?, bool, String, String?, String?)>(
      selector: (c) => (
        PaAppearance.from(c),
        c.agentName,
        c.avatarPath,
        c.isOnline,
        hostLabel(c),
        c.store.meta('ui.icon'),
        c.store.meta('ui.avatarPreset'),
      ),
      builder: (context, v, _) {
        final (look, name, avatar, online, host, icon, preset) = v;
        final t = PaTokens.of(context);
        final android = _c.androidSync != null;
        return PaSubPage(
          title: '外观',
          subtitle: '她长什么样',
          children: [
            _IdentityCard(
              name: name,
              avatar: avatar,
              status: '${online ? '在线' : '不在线'} · $host',
              busy: _busy,
              onAvatar: _upload,
              onName: () => _editName(name),
            ),
            const _MaterialPackRow(),
            PaCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _Label('头像'),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Wrap(spacing: 14, runSpacing: 14, children: [
                    for (var i = 0; i < _avatarHues.length; i++)
                      _Selectable(
                        selected: preset == '$i' || (preset == null && i == 0 && avatar == null),
                        radius: 20,
                        label: '头像 ${i + 1}',
                        onTap: () => _preset(i),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(20),
                          child: ColorFiltered(
                            colorFilter: ColorFilter.matrix(hueRotate(_avatarHues[i])),
                            child: Image(image: ResizeImage(catAsset, width: 128), width: 64, height: 64, filterQuality: FilterQuality.none),
                          ),
                        ),
                      ),
                    Pressable(
                      onTap: _upload,
                      semanticLabel: '上传头像',
                      child: CustomPaint(
                        painter: _DashedBorder(radius: 20, color: const Color(0xFFC9C8D6)),
                        child: Container(
                          width: 64,
                          height: 64,
                          decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(20)),
                          child: Center(child: PaIcon(PaIcons.plus, size: 22, color: t.text2)),
                        ),
                      ),
                    ),
                  ]),
                ),
                const SizedBox(height: 18),
                _Label('主题色'),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: Wrap(spacing: 16, children: [
                    for (var i = 0; i < _accentSwatches.length; i++)
                      _Selectable(
                        selected: look.accentIndex == i,
                        radius: 18,
                        label: _accentSwatches[i].$1,
                        onTap: () => _c.setUiPreference('theme', '$i'),
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(color: _accentSwatches[i].$2, shape: BoxShape.circle),
                        ),
                      ),
                  ]),
                ),
              ]),
            ),
            PaCard(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _Label('显示'),
                const SizedBox(height: 10),
                Segmented(
                  label: '显示模式',
                  options: const ['浅色', '深色', '跟随系统'],
                  selected: switch (look.themeMode) { ThemeMode.light => 0, ThemeMode.dark => 1, _ => 2 },
                  onSelect: (i) => _c.setUiPreference('display', '$i'),
                ),
                if (android) ...[
                  const SizedBox(height: 18),
                  _Label('App 图标'),
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.all(4),
                    child: Wrap(spacing: 22, children: [
                      for (final (i, label) in [(0, '默认'), (1, '夜间'), (2, '极简')])
                        Column(mainAxisSize: MainAxisSize.min, children: [
                          _Selectable(
                            selected: (icon ?? '0') == '$i',
                            radius: 16,
                            label: label,
                            onTap: () async {
                              await _settings.invokeMethod<void>('icon', i);
                              await _c.setUiPreference('icon', '$i');
                            },
                            child: _AppIcon(i),
                          ),
                          const SizedBox(height: 6),
                          Text(label, style: TextStyle(fontSize: 12, color: t.text2)),
                        ]),
                    ]),
                  ),
                ],
              ]),
            ),
          ],
        );
      },
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;
  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: PaTokens.of(context).muted));
}

/// Swatch / avatar with the 3px white + 2px ink selection ring.
class _Selectable extends StatelessWidget {
  const _Selectable({required this.selected, required this.radius, required this.child, required this.label, this.onTap});
  final bool selected;
  final double radius;
  final Widget child;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Semantics(
      selected: selected,
      child: Pressable(
        onTap: onTap,
        semanticLabel: label,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            boxShadow: selected
                ? [BoxShadow(color: t.ink, spreadRadius: 5), BoxShadow(color: t.card, spreadRadius: 3)]
                : const [],
          ),
          child: child,
        ),
      ),
    );
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon(this.variant);
  final int variant;
  @override
  Widget build(BuildContext context) {
    final soft = PaTokens.of(context).cardShadow;
    return switch (variant) {
      0 => ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Container(
            width: 60,
            height: 60,
            color: const Color(0xFF4655D4),
            child: Image(image: ResizeImage(catAsset, width: 120), width: 60, height: 60, filterQuality: FilterQuality.none),
          ),
        ),
      1 => Container(
          width: 60,
          height: 60,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: const Color(0xFF15161E), borderRadius: BorderRadius.circular(16), boxShadow: soft),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image(image: ResizeImage(catAsset, width: 88), width: 44, height: 44, filterQuality: FilterQuality.none),
          ),
        ),
      _ => Container(
          width: 60,
          height: 60,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16), boxShadow: soft),
          child: const Text('pa',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -.5, color: Color(0xFF15161E))),
        ),
    };
  }
}

class _IdentityCard extends StatelessWidget {
  const _IdentityCard({
    required this.name,
    required this.avatar,
    required this.status,
    required this.busy,
    required this.onAvatar,
    required this.onName,
  });
  final String name;
  final String? avatar;
  final String status;
  final bool busy;
  final VoidCallback onAvatar;
  final VoidCallback onName;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 100,
      clipBehavior: Clip.antiAlias,
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.all(Radius.circular(26)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3E4BD0), Color(0xFF5A55E8), Color(0xFF7A66F5)],
          stops: [0, .6, 1],
        ),
        boxShadow: [
          BoxShadow(color: Color(0x24282878), blurRadius: 6, offset: Offset(0, 2)),
          BoxShadow(color: Color(0x664655D4), blurRadius: 36, spreadRadius: -6, offset: Offset(0, 18)),
        ],
      ),
      child: Stack(children: [
        const Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: CardGlowPainter()))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(children: [
            Pressable(
              onTap: onAvatar,
              semanticLabel: '换头像',
              child: SizedBox(
                width: 70,
                height: 70,
                child: Stack(clipBehavior: Clip.none, children: [
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: const [
                        BoxShadow(color: Color(0xE6FFFFFF), spreadRadius: 3),
                        BoxShadow(color: Color(0x59141450), blurRadius: 24, offset: Offset(0, 12)),
                      ],
                    ),
                    child: AgentAvatar(path: avatar, size: 64, radius: 20),
                  ),
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: const BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: [BoxShadow(color: Color(0x40141450), blurRadius: 10, offset: Offset(0, 4))],
                      ),
                      child: Center(
                        child: busy
                            ? const SizedBox(
                                width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF2F3AB8)))
                            : const PaIcon(PaIcons.pencil, size: 14, color: Color(0xFF2F3AB8)),
                      ),
                    ),
                  ),
                ]),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Pressable(
                onTap: onName,
                semanticLabel: '改名字',
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 24, height: 30 / 24, fontWeight: FontWeight.w600, color: Colors.white)),
                      ),
                      const SizedBox(width: 6),
                      const PaIcon(PaIcons.pencil, size: 16, color: Color(0xB3FFFFFF)),
                    ]),
                    const SizedBox(height: 2),
                    Text(status, style: const TextStyle(fontSize: 13, color: Color(0xD9FFFFFF))),
                  ],
                ),
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _DashedBorder extends CustomPainter {
  _DashedBorder({required this.radius, required this.color});
  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color;
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, math.min(d + 4, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color || old.radius != radius;
}

class _MaterialPackRow extends StatefulWidget {
  const _MaterialPackRow();

  @override
  State<_MaterialPackRow> createState() => _MaterialPackRowState();
}

class _MaterialPackRowState extends State<_MaterialPackRow> {
  bool _importing = false;

  Future<void> _import() async {
    setState(() => _importing = true);
    final controller = PaScope.read(context);
    final pairing = controller.pairing;
    try {
      final picked = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
      final path = picked.firstOrNull?.path;
      if (!mounted || path == null) return;
      final pack = await MaterialPack.read(File(path));
      if (!mounted) return;
      final apply = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final t = PaTokens.of(ctx);
          return AlertDialog(
            title: Text(pack.name, style: PaText.name.copyWith(color: t.ink)),
            content: SizedBox(
              width: 300,
              height: 180,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: t.pageGradient,
                  image: DecorationImage(
                    image: ResizeImage(MemoryImage(pack.texture), width: 600),
                    fit: BoxFit.cover,
                    opacity: t.isDark ? .08 : .14,
                  ),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: const Center(child: PaCard(child: Text('首屏材质预览'))),
              ),
            ),
            actions: [
              PaButton('取消', kind: BtnKind.text, fg: t.muted, onTap: () => Navigator.pop(ctx)),
              PaButton('应用', kind: BtnKind.text, fg: t.ink, onTap: () => Navigator.pop(ctx, true)),
            ],
          );
        },
      );
      if (!mounted || apply != true || !identical(controller.pairing, pairing)) return;
      final directory = await getApplicationSupportDirectory();
      final file = File('${directory.path}/texture-${uuidV4()}.png');
      await file.writeAsBytes(pack.texture, flush: true);
      if (!identical(controller.pairing, pairing)) {
        await file.delete();
        return;
      }
      final old = controller.store.meta('ui.texturePath');
      await controller.setUiPreference('texturePath', file.path);
      await controller.setUiPreference('textureName', pack.name);
      if (old != null) await _delete(old);
    } on Exception catch (error) {
      if (mounted) _toast(context, error is FormatException ? error.message : '读不了这个材质包');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _delete(String path) async {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }

  @override
  Widget build(BuildContext context) {
    final controller = PaScope.read(context);
    final t = PaTokens.of(context);
    return PaSelector<(String?, String?)>(
      selector: (c) => (c.store.meta('ui.texturePath'), c.store.meta('ui.textureName')),
      builder: (context, v, _) {
        final (texture, name) = v;
        return PaCard(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SizedBox(
            height: 56,
            child: Row(children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  gradient: const SweepGradient(
                    startAngle: 0,
                    endAngle: math.pi * 2,
                    transform: GradientRotation(200 * math.pi / 180 - math.pi / 2),
                    colors: [Color(0xFF4655D4), Color(0xFFC2538A), Color(0xFFE07B2A), Color(0xFF1F9D63), Color(0xFF4655D4)],
                  ),
                ),
                foregroundDecoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0x8CFFFFFF), width: 2),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('材质包', style: TextStyle(fontSize: 15, color: t.ink)),
                  Text(texture == null ? '默认' : (name ?? '已导入'), style: TextStyle(fontSize: 12, color: t.muted)),
                ]),
              ),
              if (texture != null) ...[
                PaButton('恢复默认', kind: BtnKind.text, height: 34, fg: t.muted, onTap: _importing ? null : () async {
                  await controller.setUiPreference('texturePath', null);
                  await controller.setUiPreference('textureName', null);
                  await _delete(texture);
                }),
                const SizedBox(width: 4),
              ],
              PaButton(
                '导入',
                kind: BtnKind.primary,
                icon: PaIcons.download,
                height: 34,
                shadow: true,
                busy: _importing,
                onTap: _importing ? null : _import,
              ),
            ]),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// 声音

const _tones = {
  'alarm': '警报',
  'chime': '风铃',
  'bell': '叮咚',
  'xylophone': '木琴轻敲',
  'purr': '猫咪呼噜',
  'silent': '不响',
};

class SoundScreen extends StatefulWidget {
  const SoundScreen({super.key});

  @override
  State<SoundScreen> createState() => _SoundScreenState();
}

class _SoundScreenState extends State<SoundScreen> {
  late final _c = PaScope.read(context);
  String? _open = 'gentle';

  static const _groups = [
    ('4', '紧急来电', 'alarm', Tier.urgent),
    ('gentle', '主动来点', 'chime', Tier.gentle),
    ('3', '提醒', 'bell', Tier.remind),
  ];

  void _preview(String tone) {
    if (tone != 'silent') _settings.invokeMethod<void>('previewTone', tone);
  }

  Future<void> _choose(String group, String tone) async {
    await _c.setUiPreference('sound.$group', tone);
    _c.refreshSoundPreferences();
    _preview(tone);
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return PaSelector<(String, String, String, bool)>(
      selector: (c) => (
        c.store.meta('ui.sound.4') ?? 'alarm',
        c.store.meta('ui.sound.gentle') ?? 'chime',
        c.store.meta('ui.sound.3') ?? 'bell',
        c.store.meta('ui.sound.vibrate') != 'false',
      ),
      builder: (context, s, _) {
        final current = {'4': s.$1, 'gentle': s.$2, '3': s.$3};
        final open = _groups.where((g) => g.$1 == _open).firstOrNull;
        return PaSubPage(
          title: '声音',
          subtitle: '一听就知道是谁',
          children: [
            RowGroup(children: [
              for (final (key, label, _, tier) in _groups)
                PaRow(
                  title: label,
                  leading: _PlayDisc(tier.fg, tier.bg, onTap: () => _preview(current[key]!)),
                  value: _tones[current[key]] ?? '',
                  onTap: () => setState(() => _open = _open == key ? null : key),
                ),
              PaRow(
                title: '通知',
                leading: _PlayDisc(Tier.notify.fg, Tier.notify.bg),
                value: '不响',
                chevron: false,
              ),
            ]),
            if (open != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                decoration: BoxDecoration(
                  color: t.card,
                  borderRadius: Pa.r22,
                  boxShadow: [
                    const BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
                    BoxShadow(color: open.$4.fg.withValues(alpha: .14), blurRadius: 30, offset: const Offset(0, 14)),
                  ],
                ),
                child: Column(children: [
                  Container(
                    height: 44,
                    decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.divider))),
                    child: Row(children: [
                      Container(width: 8, height: 8, decoration: BoxDecoration(color: open.$4.fg, shape: BoxShape.circle)),
                      const SizedBox(width: 8),
                      Text(open.$2, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: open.$4.fg)),
                    ]),
                  ),
                  for (final tone in _tones.keys.where((k) => k != 'silent' || open.$1 != '4'))
                    Pressable(
                      scale: .985,
                      onTap: () => _choose(open.$1, tone),
                      child: Container(
                        height: 50,
                        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.divider))),
                        child: Row(children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(color: t.fill, shape: BoxShape.circle),
                            child: Center(
                              child: PaIcon(tone == 'silent' ? PaIcons.close : PaIcons.play, size: 12, color: t.text2),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(_tones[tone]!,
                                style: TextStyle(
                                  fontSize: 15,
                                  color: t.ink,
                                  fontWeight: current[open.$1] == tone ? FontWeight.w600 : FontWeight.w400,
                                )),
                          ),
                          if (current[open.$1] == tone) PaIcon(PaIcons.check, size: 18, color: open.$4.fg),
                        ]),
                      ),
                    ),
                  SizedBox(
                    height: 56,
                    child: Row(children: [
                      Expanded(child: Text('自己的铃声', style: TextStyle(fontSize: 15, color: open.$4.fg))),
                      PaButton('上传',
                          icon: PaIcons.upload,
                          height: 34,
                          fg: open.$4.fg,
                          bg: open.$4.bg,
                          onTap: () => _toast(context, '自己的铃声还在做，下个版本就能用')),
                      const SizedBox(width: 8),
                      PaButton('录一段',
                          icon: PaIcons.mic,
                          height: 34,
                          fg: open.$4.fg,
                          bg: open.$4.bg,
                          onTap: () => _toast(context, '自己的铃声还在做，下个版本就能用')),
                    ]),
                  ),
                ]),
              ),
            RowGroup(children: [
              PaRow(
                title: '震动',
                minHeight: 52,
                trailing: PaSwitch(
                  label: '震动',
                  value: s.$4,
                  onChanged: (v) async {
                    await _c.setUiPreference('sound.vibrate', '$v');
                    _c.refreshSoundPreferences();
                  },
                ),
              ),
            ]),
          ],
        );
      },
    );
  }
}

class _PlayDisc extends StatelessWidget {
  const _PlayDisc(this.fg, this.bg, {this.onTap});
  final Color fg;
  final Color bg;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final disc = Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
      child: Center(child: PaIcon(PaIcons.play, size: 14, color: fg)),
    );
    return onTap == null ? disc : Pressable(onTap: onTap, semanticLabel: '试听', child: disc);
  }
}

// ---------------------------------------------------------------------------
// 扩展

String _rayneoLine(OpenRayneo r) {
  final s = r.status;
  if (r.port == null) return '没有配对';
  if (s == null) return 'OpenRayneo 没在运行';
  final battery = s['batteryPercent'];
  if (s['glassesConnected'] != true) return '眼镜没连上';
  return battery == null ? '眼镜已连接' : '眼镜已连接 · $battery%';
}

class ExtensionsScreen extends StatefulWidget {
  const ExtensionsScreen({super.key});

  @override
  State<ExtensionsScreen> createState() => _ExtensionsScreenState();
}

class _ExtensionsScreenState extends State<ExtensionsScreen> {
  late final _r = PaScope.read(context).openRayneo;
  bool _busy = false;
  DateTime? _scannedAt;

  @override
  void initState() {
    super.initState();
    _run(_r.refresh);
  }

  Future<void> _run(Future<void> Function() op) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
    } on Exception {
      if (mounted) _toast(context, '暂时连不上 OpenRayneo');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _scan() => _run(() async {
        final found = await _r.discover(OpenRayneo.defaultPort);
        _scannedAt = DateTime.now();
        if (!mounted) return;
        if (found) {
          await _pair(OpenRayneo.defaultPort);
        } else {
          _toast(context, '这台手机上没扫到 OpenRayneo，可以手动填端口');
        }
      });

  Future<void> _manual() async {
    final port = await _askText(context, '手动填地址', '127.0.0.1 的端口', '${_r.port ?? OpenRayneo.defaultPort}',
        number: true);
    final target = int.tryParse(port?.trim() ?? '');
    if (target == null) return;
    if (target < 1 || target > 65535) {
      if (mounted) _toast(context, '端口要在 1–65535 之间');
      return;
    }
    await _run(() async {
      if (!await _r.discover(target)) {
        if (mounted) _toast(context, '这个端口上没有 OpenRayneo');
        return;
      }
      await _pair(target);
    });
  }

  Future<void> _pair(int port) async {
    final code = await _askText(context, '配对 OpenRayneo', '眼镜 App 里显示的一次性配对码', '');
    if (code == null || code.trim().isEmpty) return;
    try {
      await _r.pair(port, code.trim());
    } on OpenRayneoException catch (e) {
      if (mounted) _toast(context, _rayneoError(e.status));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final status = _r.status;
    final paired = _r.port != null;
    final ago = _scannedAt == null ? null : DateTime.now().difference(_scannedAt!);
    return PaSubPage(
      title: '扩展',
      subtitle: '让她多一双手',
      trailing: _busy ? const SizedBox(width: 44, height: 44, child: Center(child: _SmallSpinner())) : null,
      children: [
        if (paired) ...[
          const SectionLabel('已连接'),
          Pressable(
            scale: .985,
            onTap: () => pushPage(context, const OpenRayneoScreen()).then((_) {
              if (mounted) setState(() {});
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              decoration: BoxDecoration(
                color: t.card,
                borderRadius: Pa.r22,
                boxShadow: const [
                  BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
                  BoxShadow(color: Color(0x1A28285A), blurRadius: 28, offset: Offset(0, 12)),
                ],
              ),
              child: SizedBox(
                height: 76,
                child: Row(children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFF15161E),
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: const [BoxShadow(color: Color(0x4015161E), blurRadius: 14, offset: Offset(0, 6))],
                    ),
                    child: const Center(child: PaIcon(PaIcons.glasses, size: 22, color: Colors.white)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('OpenRayneo', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: t.ink)),
                      const SizedBox(height: 2),
                      Row(children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: status?['glassesConnected'] == true ? Pa.green : Pa.offlineGrey,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(_rayneoLine(_r), style: TextStyle(fontSize: 13, color: t.muted)),
                      ]),
                    ]),
                  ),
                  PaSwitch(
                    label: '启用 OpenRayneo',
                    value: status?['enabled'] == true,
                    onChanged: status == null || _busy ? null : (v) => _run(() => _r.update({'enabled': v})),
                  ),
                ]),
              ),
            ),
          ),
        ],
        const SectionLabel('添加'),
        RowGroup(children: [
          PaRow(
            title: '扫描这台手机',
            disc: (PaIcons.radar, Disc.indigo),
            value: ago == null ? null : (ago.inMinutes < 1 ? '刚刚' : '${ago.inMinutes} 分钟前'),
            onTap: _busy ? null : _scan,
          ),
          PaRow(
            title: '手动填地址',
            disc: (PaIcons.plus, Disc.grey),
            value: '127.0.0.1:${_r.port ?? OpenRayneo.defaultPort}',
            onTap: _busy ? null : _manual,
          ),
        ]),
      ],
    );
  }
}

String _rayneoError(int status) => switch (status) {
      401 => '配对失效了，重新配对一次',
      403 => '配对码不对，或眼镜那边没开权限',
      429 => '试得太多了，换个新配对码',
      _ => 'OpenRayneo 暂时处理不了',
    };

Future<String?> _askText(BuildContext context, String title, String hint, String initial, {bool number = false}) async {
  final text = TextEditingController(text: initial);
  final t = PaTokens.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title, style: PaText.name.copyWith(color: t.ink)),
      content: TextField(
        controller: text,
        autofocus: true,
        keyboardType: number ? TextInputType.number : TextInputType.text,
        decoration: InputDecoration(hintText: hint),
      ),
      actions: [
        PaButton('取消', kind: BtnKind.text, fg: t.muted, onTap: () => Navigator.pop(ctx, false)),
        PaButton('好', kind: BtnKind.text, fg: t.ink, onTap: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  final value = text.text;
  text.dispose();
  return ok == true ? value : null;
}

class _SmallSpinner extends StatelessWidget {
  const _SmallSpinner();
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: PaTokens.of(context).muted),
      );
}

// ---------------------------------------------------------------------------
// OpenRayneo

class OpenRayneoScreen extends StatefulWidget {
  const OpenRayneoScreen({super.key});

  @override
  State<OpenRayneoScreen> createState() => _OpenRayneoScreenState();
}

class _OpenRayneoScreenState extends State<OpenRayneoScreen> {
  late final _r = PaScope.read(context).openRayneo;
  bool _busy = false;

  static const _abilities = ['在眼镜上显示她的话', '把通知推到眼镜', '听眼镜的语音指令', '调眼镜的亮度和模式', '用眼镜拍照给她看'];

  @override
  void initState() {
    super.initState();
    _run(_r.refresh);
  }

  Future<void> _run(Future<void> Function() op) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await op();
    } on OpenRayneoException catch (e) {
      if (mounted) _toast(context, _rayneoError(e.status));
    } on Exception {
      if (mounted) _toast(context, '暂时连不上 OpenRayneo');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _disconnect() async {
    await _run(_r.disconnect);
    if (mounted && _r.port == null) Navigator.maybePop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final s = _r.status;
    final permissions = s?['permissions'] as Map?;
    final capabilities = s?['capabilities'] as Map?;
    final tiers = (s?['tiers'] as List? ?? const []).whereType<int>().toSet();
    final connected = s?['glassesConnected'] == true;
    return PaSubPage(
      title: 'OpenRayneo',
      subtitle: _rayneoLine(_r).split(' · ').first,
      trailing: _busy
          ? const SizedBox(width: 44, height: 44, child: Center(child: _SmallSpinner()))
          : RoundButton(icon: PaIcons.sync, label: '刷新', onTap: () => _run(_r.refresh)),
      children: [
        Container(
          height: 112,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: const BoxDecoration(
            borderRadius: BorderRadius.all(Radius.circular(26)),
            gradient: RadialGradient(
              center: Alignment(.6, -1),
              radius: 1.2,
              colors: [Color(0xFF3A3850), Color(0xFF1C1B26)],
              stops: [0, .7],
            ),
            boxShadow: [
              BoxShadow(color: Color(0x2E141428), blurRadius: 6, offset: Offset(0, 2)),
              BoxShadow(color: Color(0x7314143C), blurRadius: 36, spreadRadius: -8, offset: Offset(0, 18)),
            ],
          ),
          child: Row(children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(color: const Color(0x1AFFFFFF), borderRadius: BorderRadius.circular(20)),
              child: const Center(child: PaIcon(PaIcons.glasses, size: 30, color: Colors.white)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: connected ? const Color(0xFF5BE07E) : const Color(0xFF8A8A99),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    s?['batteryPercent'] != null ? '电量 ${s!['batteryPercent']}%' : (connected ? '已连接' : '眼镜没连上'),
                    style: const TextStyle(fontSize: 13, color: Color(0xCCFFFFFF)),
                  ),
                ]),
                const SizedBox(height: 3),
                Text('127.0.0.1:${_r.port ?? '—'}',
                    style: const TextStyle(fontSize: 13, color: Color(0xA6FFFFFF), fontFamily: 'Menlo', fontFamilyFallback: ['monospace'])),
              ]),
            ),
            Align(
              alignment: Alignment.topCenter,
              child: PaButton('断开',
                  height: 30, fontSize: 13, fg: Colors.white, bg: const Color(0x24FFFFFF), onTap: _busy ? null : _disconnect),
            ),
          ]),
        ),
        if (s != null) ...[
          const SectionLabel('她能做什么'),
          RowGroup(children: [
            for (var i = 0; i < _abilities.length; i++)
              PaRow(
                title: _abilities[i],
                subtitle: capabilities?[OpenRayneo.permissions[i]] == true ? null : '这副眼镜不支持',
                minHeight: 52,
                trailing: PaSwitch(
                  label: _abilities[i],
                  value: permissions?[OpenRayneo.permissions[i]] == true,
                  onChanged: _busy || capabilities?[OpenRayneo.permissions[i]] != true
                      ? null
                      : (v) => _run(() => _r.update({
                            'permissions': {OpenRayneo.permissions[i]: v},
                          })),
                ),
              ),
          ]),
          const SectionLabel('推到眼镜'),
          PaCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final tier in [Tier.urgent, Tier.remind, Tier.notify, Tier.digest])
                _TierToggle(
                  tier: tier,
                  on: tiers.contains(tier.level),
                  onTap: _busy
                      ? null
                      : () {
                          final next = {...tiers};
                          if (!next.remove(tier.level)) next.add(tier.level);
                          _run(() => _r.update({'tiers': next.toList()..sort()}));
                        },
                ),
            ]),
          ),
        ] else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text('打开眼镜上的 OpenRayneo 后再刷新', style: PaText.caption.copyWith(color: t.muted)),
          ),
      ],
    );
  }
}

class _TierToggle extends StatelessWidget {
  const _TierToggle({required this.tier, required this.on, this.onTap});
  final Tier tier;
  final bool on;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: on ? tier.bg : t.card,
          borderRadius: BorderRadius.circular(18),
          border: on ? null : Border.all(color: const Color(0xFFE2E2EA)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (on) ...[PaIcon(PaIcons.check, size: 14, color: tier.fg), const SizedBox(width: 6)],
          Text(tier.label,
              style: TextStyle(fontSize: 14, fontWeight: on ? FontWeight.w600 : FontWeight.w400, color: on ? tier.fg : t.muted)),
        ]),
      ),
    );
  }
}
