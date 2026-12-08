// "⋯" menu (NewMenu). Log, board and events have no protocol yet: shown
// disabled, without numbers.

import 'package:material_ui/material_ui.dart';

import '../net/connection.dart';
import '../state/pa_controller.dart';
import 'app.dart';
import 'settings_screen.dart';
import 'theme.dart';
import 'widgets/common.dart';

Future<void> showMenuSheet(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const MenuSheet(),
    );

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

class MenuSheet extends StatelessWidget {
  const MenuSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    void open(Widget page) {
      Navigator.pop(context);
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SheetHandle(),
          const SizedBox(height: 8),
          Row(
            children: [
              AgentAvatar(path: c.avatarPath, size: 56, radius: 18, grey: c.isOffline),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(c.agentName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Row(children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(color: c.isOnline ? Pa.green : Pa.offlineGrey, shape: BoxShape.circle),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '${c.isOnline ? '在线' : '不在线'} · ${c.pairing?.device.name ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, color: Pa.muted),
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 12,
            crossAxisSpacing: 12,
            childAspectRatio: 1.45,
            children: [
              const _Tile(
                icon: Icons.schedule_rounded,
                iconBg: Color(0xFFF1E8FF),
                iconFg: Color(0xFF7240D6),
                title: '她做了什么',
                sub: '还没开放',
              ),
              const _Tile(
                icon: Icons.grid_view_rounded,
                iconBg: Pa.indigoSoft,
                iconFg: Pa.indigo,
                title: '看板',
                sub: '还没开放',
              ),
              const _Tile(
                icon: Icons.receipt_long_outlined,
                iconBg: Color(0xFFFFEDE3),
                iconFg: Color(0xFFC2531F),
                title: '事件',
                sub: '还没开放',
              ),
              _Tile(
                icon: Icons.notifications_none_rounded,
                iconBg: const Color(0xFFFCE8F1),
                iconFg: const Color(0xFFB0457A),
                title: '她怎么找你',
                sub: '这台手机的通知',
                onTap: () => open(const NotifySettingsScreen()),
              ),
            ],
          ),
          const SizedBox(height: 18),
          PaCard(
            radius: 20,
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _Row(label: '连接', value: connectionSummary(c), onTap: () => open(const DeviceScreen())),
                const Divider(height: 1, thickness: 1, color: Pa.divider, indent: 16, endIndent: 16),
                _Row(label: '本机与配对', value: c.pairing?.device.name ?? '', onTap: () => open(const DeviceScreen())),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const Center(child: Text('名字和头像在电脑网页里改', style: TextStyle(fontSize: 12, color: Color(0xFF9A9BAA)))),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.iconBg,
    required this.iconFg,
    required this.title,
    required this.sub,
    this.onTap,
  });
  final IconData icon;
  final Color iconBg;
  final Color iconFg;
  final String title;
  final String sub;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Opacity(
        opacity: onTap == null ? .5 : 1,
        child: Container(
          decoration: const BoxDecoration(borderRadius: Pa.r22, boxShadow: Pa.softShadow),
          child: Material(
            color: Pa.card,
            borderRadius: Pa.r22,
            child: InkWell(
              borderRadius: Pa.r22,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(color: iconBg, shape: BoxShape.circle),
                      child: Icon(icon, size: 18, color: iconFg),
                    ),
                    const Spacer(),
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                    Text(sub, style: const TextStyle(fontSize: 13, color: Pa.time)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, required this.onTap});
  final String label;
  final String value;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: Pa.r20,
        child: SizedBox(
          height: 52,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(child: Text(label, style: const TextStyle(fontSize: 15))),
                Text(value, style: const TextStyle(fontSize: 14, color: Pa.time)),
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right_rounded, size: 18, color: Pa.chevron),
              ],
            ),
          ),
        ),
      );
}
