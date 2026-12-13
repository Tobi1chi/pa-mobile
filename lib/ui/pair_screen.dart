// Pairing (NewPair): scan `pa-app://pair?host=…&code=…`, or type the base URL
// and code. The human scans and grants the camera permission.

import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../net/host_api.dart';
import '../protocol/pair_uri.dart';
import 'app.dart';
import 'theme.dart';
import 'widgets/common.dart';

String pairErrorText(PairError e) => switch (e) {
  PairError.notFound => '这个配对码不对，或者已经用过了。在电脑上重新生成一个',
  PairError.expired => '配对码过期了（5 分钟内有效），在电脑上重新生成一个',
  PairError.tooMany => '试错太多次了，等一分钟再试',
  PairError.badRequest => '主机看不懂这次请求，App 可能需要更新',
  PairError.network => '连不上主机。确认和电脑在同一 Wi-Fi，或检查远程中继是否在线',
  PairError.server => '主机没接受这次配对，稍后再试',
};

enum PairMode { scanner, manual }

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, this.initialMode, this.returnOnPaired = false});
  final PairMode? initialMode;
  final bool returnOnPaired;
  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final _scanner = MobileScannerController(
    autoStart: false,
    formats: const [BarcodeFormat.qrCode],
  );
  bool _scanning = false;
  bool _manual = false;
  bool _busy = false;
  String? _error;

  final _base = TextEditingController();
  final _code = TextEditingController();
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _manual = widget.initialMode == PairMode.manual;
    if (widget.initialMode == PairMode.scanner) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startScan();
      });
    }
  }

  @override
  void dispose() {
    _scanner.dispose();
    _base.dispose();
    _code.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _startScan() async {
    setState(() {
      _scanning = true;
      _error = null;
    });
    try {
      await _scanner.start();
    } catch (_) {
      // errorBuilder shows what went wrong.
    }
  }

  Future<void> _onDetect(BarcodeCapture cap) async {
    if (_busy) return;
    for (final b in cap.barcodes) {
      final raw = b.rawValue;
      if (raw == null) continue;
      final t = PairTarget.parse(raw);
      if (t == null) {
        setState(() => _error = '这不是配对二维码。要扫电脑上「添加手机」那里的码');
        continue;
      }
      await _scanner.stop();
      await _pairTarget(t);
      return;
    }
  }

  Future<void> _pairTarget(PairTarget target, {String? name}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await PaScope.read(context).pairWithTarget(target, deviceName: name);
      if (mounted && widget.returnOnPaired) Navigator.pop(context);
    } on PairException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = pairErrorText(e.kind);
        _busy = false;
      });
      if (_scanning && !_manual) await _scanner.start();
    }
  }

  Future<void> _submitManual() async {
    final raw = _base.text.trim();
    // Allow pasting the full `pa-remote://pair?...` or `pa-app://pair?...` link directly!
    final parsedUri = PairTarget.parse(raw);
    if (parsedUri != null) {
      await _pairTarget(parsedUri, name: _name.text);
      return;
    }
    final base = normalizeBaseUrl(raw);
    final code = _code.text.trim();
    if (base == null) {
      setState(() => _error = '填配对链接（pa-remote://pair…）或主机地址（https://…）');
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = '填一下配对码');
      return;
    }
    await _pairTarget(
      PairTarget(baseUrl: base, code: code),
      name: _name.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final t = PaTokens.of(context);
    final greeting = c.unpairedReason ?? '在电脑上打开她的网页，扫一下那里的二维码，她就能找到你。';
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: t.isDark ? t.pageGradient : Pa.pairGradient,
        ),
        child: CustomPaint(
          painter: t.isDark ? null : const _PairGlowPainter(),
          child: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white, width: 3),
                      ),
                      child: const AgentAvatar(
                        path: null,
                        size: 44,
                        radius: 14,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: t.card,
                          borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(6),
                            topRight: Radius.circular(18),
                            bottomLeft: Radius.circular(18),
                            bottomRight: Radius.circular(18),
                          ),
                          boxShadow: t.cardShadow,
                        ),
                        child: Text(
                          greeting,
                          style: const TextStyle(fontSize: 15, height: 22 / 15),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 28),
                if (!_manual) ...[
                  Center(child: _scanBox()),
                  const SizedBox(height: 14),
                  Center(
                    child: Text(
                      '网页里：设置 → 通道 → 添加手机',
                      style: TextStyle(fontSize: 13, color: t.muted),
                    ),
                  ),
                  const SizedBox(height: 24),
                  PaCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    child: Column(
                      children: [
                        _check(
                          ok: true,
                          title: 'PA Remote 加密直连',
                          sub: '无需 Tailscale，局域网优先并自动切换零知识中继',
                        ),
                        Divider(height: 1, thickness: 1, color: t.divider),
                        ValueListenableBuilder<MobileScannerState>(
                          valueListenable: _scanner,
                          builder: (context, camera, _) => _check(
                            ok: camera.hasCameraPermission,
                            title: '相机',
                            sub:
                                camera.error?.errorCode ==
                                    MobileScannerErrorCode.permissionDenied
                                ? '权限未开启'
                                : '扫码要用',
                            action:
                                camera.isRunning || camera.isStarting || _busy
                                ? null
                                : PaButton(
                                    '允许',
                                    kind: BtnKind.primary,
                                    height: 32,
                                    fontSize: 13,
                                    onTap: _startScan,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else
                  _manualForm(),
                if (_error != null) ...[
                  const SizedBox(height: 14),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: t.danger),
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: 14),
                  const Center(
                    child: Text(
                      '正在配对…',
                      style: TextStyle(fontSize: 13, color: Pa.muted),
                    ),
                  ),
                ],
                const SizedBox(height: 24),
                Center(
                  child: TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            if (!_manual && _scanning) await _scanner.stop();
                            setState(() {
                              _manual = !_manual;
                              _error = null;
                              if (_manual) _scanning = false;
                            });
                          },
                    child: Text(
                      _manual ? '回去扫码' : '扫不了？手动输入地址和配对码',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: t.accent,
                      ),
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

  Widget _scanBox() => ClipRRect(
    borderRadius: BorderRadius.circular(32),
    child: Container(
      width: 240,
      height: 240,
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(-.2, -.3),
          colors: [Color(0xFF3A3850), Color(0xFF1C1B26)],
          stops: [0, .7],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_scanning)
            MobileScanner(
              controller: _scanner,
              onDetect: _onDetect,
              errorBuilder: (ctx, e) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    e.errorCode == MobileScannerErrorCode.permissionDenied
                        ? '相机没被允许。可以在系统设置里打开，或者手动输入'
                        : '相机打不开，试试手动输入',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            )
          else
            Center(
              child: TextButton(
                onPressed: _startScan,
                child: const Text(
                  '点这里开始扫码',
                  style: TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ),
            ),
          const _Corners(),
        ],
      ),
    ),
  );

  Widget _check({
    required bool? ok,
    required String title,
    required String sub,
    Widget? action,
  }) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 58),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: ok == true
                  ? Pa.green
                  : (ok == false ? Pa.amberSoft : Pa.fill),
              shape: BoxShape.circle,
            ),
            child: ok == true
                ? const PaIcon(PaIcons.check, size: 16, color: Colors.white)
                : Center(
                    child: Text(
                      ok == false ? '!' : 'i',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: ok == false ? Pa.amber : Pa.muted,
                      ),
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 15)),
                Text(
                  sub,
                  style: const TextStyle(fontSize: 12, color: Pa.faint),
                ),
              ],
            ),
          ),
          ?action,
        ],
      ),
    ),
  );

  Widget _manualForm() {
    final t = PaTokens.of(context);
    InputDecoration deco(String label, String hint) => InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: t.card,
      hintStyle: TextStyle(color: t.placeholder),
      labelStyle: TextStyle(color: t.muted),
      floatingLabelStyle: TextStyle(color: t.ink),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: t.divider),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: t.ink),
      ),
    );
    final c = PaScope.read(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _base,
          keyboardType: TextInputType.url,
          autocorrect: false,
          decoration: deco('配对链接或主机地址', 'pa-remote://pair… 或 https://…'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _code,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          decoration: deco('配对码', '电脑上显示的那串码'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _name,
          decoration: deco('这台手机叫什么', c.defaultDeviceName),
        ),
        const SizedBox(height: 18),
        PaButton(
          '配对',
          kind: BtnKind.primary,
          height: 54,
          fontSize: 16,
          expand: true,
          shadow: true,
          busy: _busy,
          onTap: _busy ? null : _submitManual,
        ),
      ],
    );
  }
}

class _Corners extends StatelessWidget {
  const _Corners();
  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: CustomPaint(painter: _CornerPainter()));
}

class _CornerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const inset = 26.0;
    const len = 34.0;
    const r = 12.0;
    void corner(double x, double y, double dx, double dy) {
      final path = Path()
        ..moveTo(x, y + dy * len)
        ..lineTo(x, y + dy * r)
        ..quadraticBezierTo(x, y, x + dx * r, y)
        ..lineTo(x + dx * len, y);
      canvas.drawPath(path, p);
    }

    corner(inset, inset, 1, 1);
    corner(size.width - inset, inset, -1, 1);
    corner(inset, size.height - inset, 1, -1);
    corner(size.width - inset, size.height - inset, -1, -1);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// NewPair background glows: lilac top-left, peach right (CSS radial circles).
class _PairGlowPainter extends CustomPainter {
  const _PairGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    void glow(Offset c, double r, Color color) => canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)])
            .createShader(Rect.fromCircle(center: c, radius: r)),
    );
    glow(const Offset(70, 30), 170, const Color(0x6BA096FF));
    glow(Offset(size.width - 30, 180), 160, const Color(0x6BFFCDB4));
  }

  @override
  bool shouldRepaint(_PairGlowPainter oldDelegate) => false;
}
