// "⋯" menu (NewMenu): profile card, four entry tiles and one settings row.

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../net/connection.dart';
import '../state/pa_controller.dart';
import 'app.dart';
import 'dashboard_screen.dart';
import 'pa_selectors.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

Future<void> showMenuSheet(BuildContext context) {
  FocusManager.instance.primaryFocus?.unfocus();
  return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0xB38E8C9E),
      builder: (_) => const MenuSheet(),
    );
}

String connectionSummary(PaController c) {
  final s = c.connState;
  if (s.phase == ConnPhase.online) {
    final rtt = s.rtt;
    return rtt == null ? '已连接' : '已连接 · ${rtt.inMilliseconds} ms';
  }
  if (s.phase == ConnPhase.stopped) {
    return switch (s.stopReason) {
      StopReason.replaced => '在别处连上了',
      StopReason.version => '需要更新 App',
      _ => '已断开',
    };
  }
  if (c.isOffline) return '连不上';
  return '正在连接…';
}

String hostLabel(PaController c) => c.store.meta('ui.hostLabel') ?? '主机';

Future<void> pushPage(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

class MenuSheet extends StatefulWidget {
  const MenuSheet({super.key});

  @override
  State<MenuSheet> createState() => _MenuSheetState();
}

class _MenuSheetState extends State<MenuSheet> {
  late final _c = PaScope.read(context);
  late DashSummary _summary = DashSummary.of(_c.cachedMobileDashboard, _c.store.meta('rayneo.activity'));

  @override
  void initState() {
    super.initState();
    if (_c.pairing?.remote != null && _c.isOnline) unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final data = await _c.loadMobileDashboard();
      if (mounted) setState(() => _summary = DashSummary.of(data, _c.store.meta('rayneo.activity')));
    } on Exception {
      // Keep the cached numbers.
    }
  }

  void _open(Widget page) {
    final nav = Navigator.of(context);
    nav.pop();
    nav.push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final remote = PaScope.read(context).pairing?.remote != null;
    final s = _summary;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        decoration: BoxDecoration(
          color: t.bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          boxShadow: const [BoxShadow(color: Color(0x2E141428), blurRadius: 40, offset: Offset(0, -10))],
        ),
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 32),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 5,
                  decoration: BoxDecoration(color: const Color(0xFFCFCED8), borderRadius: BorderRadius.circular(3)),
                ),
              ),
              const SizedBox(height: 18),
              const _ProfileCard(),
              const SizedBox(height: 18),
              Row(children: [
                Expanded(
                  child: _Tile(
                    icon: PaIcons.clockThin,
                    disc: Disc.purple,
                    title: '她做了什么',
                    sub: remote ? '今天 ${s.activityToday} 件' : '要用 PA Remote 配对',
                    onTap: remote ? () => _open(const DashboardScreen(DashboardPage.activity)) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _Tile(
                    icon: PaIcons.board,
                    disc: Disc.indigo,
                    title: '看板',
                    sub: _c.cachedMobileDashboard != null ? '${s.following} 件在跟' : '本机 ${_c.pendingApprovals.length} 件等你',
                    onTap: () => _open(const DashboardScreen(DashboardPage.board)),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: _Tile(
                    icon: PaIcons.list,
                    disc: Disc.orange,
                    title: '事件',
                    sub: remote ? '今天 ${s.eventsToday} 条' : '要用 PA Remote 配对',
                    onTap: remote ? () => _open(const DashboardScreen(DashboardPage.events)) : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _Tile(
                    icon: PaIcons.bell,
                    disc: Disc.pink,
                    title: '通知与来电',
                    sub: '勿扰 · 来电 · 早晚报',
                    onTap: () => _open(const NotifySettingsScreen()),
                  ),
                ),
              ]),
              const SizedBox(height: 18),
              Pressable(
                onTap: () => _open(const SettingsHomeScreen()),
                child: Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(color: t.card, borderRadius: Pa.r20, boxShadow: t.cardShadow),
                  child: Row(children: [
                    IconDisc(PaIcons.gear, fg: Disc.grey.$1, bg: t.fill, size: 32),
                    const SizedBox(width: 12),
                    Expanded(child: Text('设置', style: TextStyle(fontSize: 15, color: t.ink))),
                    PaSelector<String>(
                      selector: connectionSummary,
                      builder: (_, v, _) => Text(v, style: TextStyle(fontSize: 14, color: t.muted)),
                    ),
                    const SizedBox(width: 8),
                    PaIcon(PaIcons.chevronRight, size: 18, color: t.placeholder),
                  ]),
                ),
              ),
            ],
          )),
        ),
      ),
    );
  }
}

class _ProfileCard extends StatelessWidget {
  const _ProfileCard();

  @override
  Widget build(BuildContext context) {
    return PaSelector<(String, String?, bool, String, int?, String?)>(
      selector: (c) => (c.agentName, c.avatarPath, c.isOnline, hostLabel(c), c.daysTogether, c.remoteTunnel?.transportPath),
      builder: (context, v, _) {
        final (name, avatar, online, host, days, path) = v;
        final status = !online ? '不在线' : switch (path) {
          'lan' => '在线 · 局域网直连',
          'relay' => '在线 · 中继连接',
          'iroh-direct' => '在线 · Iroh 直连',
          'iroh-relay' => '在线 · Iroh 中继',
          _ => '在线',
        };
        return Container(
          constraints: const BoxConstraints(minHeight: 120),
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            gradient: online
                ? const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF3E4BD0), Color(0xFF5A55E8), Color(0xFF7A66F5)],
                    stops: [0, .6, 1],
                  )
                : const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFF6E6F7E), Color(0xFF8A8A99)],
                  ),
            boxShadow: [
              BoxShadow(
                color: online ? const Color(0x4D4655D4) : const Color(0x33282838),
                blurRadius: 36,
                offset: const Offset(0, 18),
              ),
            ],
          ),
          child: Stack(children: [
            const Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: CardGlowPainter()))),
            Positioned(
              right: 20,
              top: 22,
              child: Transform.rotate(
                angle: rad(6),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(22),
                    boxShadow: const [
                      BoxShadow(color: Color(0xE6FFFFFF), spreadRadius: 3),
                      BoxShadow(color: Color(0x59141450), blurRadius: 24, offset: Offset(0, 12)),
                    ],
                  ),
                  child: AgentAvatar(path: avatar, size: 76, radius: 22, grey: !online),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 106, 18),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 24, height: 30 / 24, fontWeight: FontWeight.w600, color: Colors.white)),
                  const SizedBox(height: 4),
                  Row(children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: online ? const Color(0xFF5BE07E) : const Color(0xFFC9C8D6),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Flexible(child: Text('$status · $host',
                        maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, height: 18 / 13, color: Color(0xD9FFFFFF)))),
                  ]),
                  if (days != null) ...[
                    const SizedBox(height: 8),
                    Container(
                      height: 24,
                      padding: const EdgeInsets.fromLTRB(10, 4, 10, 0),
                      decoration: BoxDecoration(color: const Color(0x2EFFFFFF), borderRadius: BorderRadius.circular(12)),
                      child: Text('陪你第 $days 天',
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white)),
                    ),
                  ],
                ],
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// Two soft glows used by the gradient identity cards (menu, appearance).
class CardGlowPainter extends CustomPainter {
  const CardGlowPainter();

  @override
  void paint(Canvas canvas, Size size) {
    void glow(Offset c, double r, Color color) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(colors: [color, color.withValues(alpha: 0)], stops: const [0, .7])
              .createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    // CSS radial-gradient(circle) sizes to the farthest corner: r·√2.
    glow(Offset(size.width - 60, 40), 141, const Color(0x47FFFFFF));
    glow(Offset(60, size.height), 127, const Color(0x59FFBE96));
  }

  @override
  bool shouldRepaint(CardGlowPainter oldDelegate) => false;
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.disc, required this.title, required this.sub, this.onTap});
  final PaIconData icon;
  final (Color, Color) disc;
  final String title;
  final String sub;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Pressable(
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? .55 : 1,
        child: Container(
          height: 112,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: t.card, borderRadius: Pa.r22, boxShadow: t.cardShadow),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              IconDisc(icon, fg: disc.$1, bg: disc.$2),
              const Spacer(),
              Text(title, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: t.ink)),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: t.muted)),
            ],
          ),
        ),
      ),
    );
  }
}
