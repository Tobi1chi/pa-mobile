// "她怎么找你" (NewSettings) limited to what exists on this phone, and the
// connection / device page. Server-side preferences (勿扰, 来电名单, 早报,
// 备选通道) have no protocol yet and are not shown.

import 'package:material_ui/material_ui.dart';

import '../net/connection.dart';
import 'app.dart';
import 'format.dart';
import 'menu_sheet.dart';
import 'theme.dart';
import 'widgets/common.dart';

class _Page extends StatelessWidget {
  const _Page({required this.title, required this.subtitle, required this.children});
  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFFF1ECFF), Pa.bg],
              stops: [0, .26],
            ),
          ),
          child: SafeArea(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: RoundIconButton(
                      icon: Icons.chevron_left_rounded,
                      label: '返回',
                      onTap: () => Navigator.pop(context),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 28, height: 36 / 28, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      Text(subtitle, style: const TextStyle(fontSize: 14, color: Pa.muted)),
                    ],
                  ),
                ),
                for (final c in children) ...[const SizedBox(height: 14), c],
              ],
            ),
          ),
        ),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => PaCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Column(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const Divider(height: 1, thickness: 1, color: Pa.divider),
              children[i],
            ],
          ],
        ),
      );
}

class _Line extends StatelessWidget {
  const _Line({required this.title, this.sub, this.trailing, this.onTap});
  final String title;
  final String? sub;
  final Widget? trailing;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 15)),
                      if (sub != null) Text(sub!, style: const TextStyle(fontSize: 12, color: Pa.faint)),
                    ],
                  ),
                ),
                if (trailing != null) ...[const SizedBox(width: 12), trailing!],
              ],
            ),
          ),
        ),
      );
}

Widget _value(String s) => Text(s, style: const TextStyle(fontSize: 14, color: Pa.muted));

class NotifySettingsScreen extends StatefulWidget {
  const NotifySettingsScreen({super.key});
  @override
  State<NotifySettingsScreen> createState() => _NotifySettingsScreenState();
}

class _NotifySettingsScreenState extends State<NotifySettingsScreen> {
  bool? _enabled;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final ok = await PaScope.read(context).notifier.enabled();
    if (mounted) setState(() => _enabled = ok);
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final p = c.prefs;
    return _Page(
      title: '她怎么找你',
      subtitle: '这里是这台手机自己的通知。勿扰、急事名单和早报在电脑网页里设置',
      children: [
        _Section(children: [
          _Line(
            title: '让她能叫你',
            sub: '通知权限',
            trailing: _enabled == true
                ? _granted()
                : Pill(
                    label: '允许',
                    kind: PillKind.dark,
                    height: 32,
                    fontSize: 13,
                    onTap: () async {
                      await c.requestNotificationPermission();
                      await _refresh();
                    },
                  ),
          ),
          _Line(
            title: '让她能打给你',
            sub: '全屏来电权限 · Android',
            trailing: Pill(label: '去设置', height: 32, fontSize: 13, onTap: c.requestFullScreenPermission),
          ),
        ]),
        _Section(children: [
          _Line(
            title: '轻敲',
            sub: '2 档 · 静默通知，今天内看就行',
            trailing: Switch(value: p.silent, onChanged: (v) => c.setPrefs(p.copyWith(silent: v))),
          ),
          _Line(
            title: '叫你',
            sub: '3 档 · 响铃，带同意 / 不同意按钮',
            trailing: Switch(value: p.ring, onChanged: (v) => c.setPrefs(p.copyWith(ring: v))),
          ),
          _Line(
            title: '急事来电',
            sub: '4 档 · 全屏来电；关掉就改成响铃通知',
            trailing: Switch(value: p.call, onChanged: (v) => c.setPrefs(p.copyWith(call: v))),
          ),
        ]),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 6),
          child: Text(
            '只有 App 还在运行时才会弹这些通知。App 被系统关掉后，她会改走备选通道找你。',
            style: TextStyle(fontSize: 12, height: 1.5, color: Pa.faint),
          ),
        ),
      ],
    );
  }

  Widget _granted() => Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: const Color(0x1F34C759), borderRadius: BorderRadius.circular(16)),
        child: const Text('已允许', style: TextStyle(fontSize: 13, color: Pa.greenText, fontWeight: FontWeight.w500)),
      );
}

/// Masks the host so screenshots don't carry a tailnet name.
String maskHost(Uri u) {
  final h = u.host;
  final shown = h.length <= 4 ? h : '${h.substring(0, 3)}…';
  return '${u.scheme}://$shown';
}

class DeviceScreen extends StatefulWidget {
  const DeviceScreen({super.key});
  @override
  State<DeviceScreen> createState() => _DeviceScreenState();
}

class _DeviceScreenState extends State<DeviceScreen> {
  bool _reveal = false;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final p = c.pairing;
    final s = c.connState;
    String? retry;
    if (s.phase == ConnPhase.waiting && s.retryAt != null) {
      final left = s.retryAt!.difference(DateTime.now()).inSeconds;
      retry = left > 0 ? '$left 秒后重试' : '马上重试';
    }
    return _Page(
      title: '连接与本机',
      subtitle: '手机经 Tailscale 连到家里的主机',
      children: [
        _Section(children: [
          _Line(title: '状态', trailing: _value(connectionSummary(c))),
          if (c.offlineSince != null)
            _Line(title: '断开了', trailing: _value(duration(DateTime.now().difference(c.offlineSince!)))),
          if (p != null)
            _Line(
              title: '主机',
              sub: _reveal ? '点一下藏起来' : '点一下显示完整地址',
              trailing: Flexible(
                child: Text(_reveal ? p.baseUrl.toString() : maskHost(p.baseUrl),
                    textAlign: TextAlign.end,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14, color: Pa.muted)),
              ),
              onTap: () => setState(() => _reveal = !_reveal),
            ),
          if (!c.isOnline)
            _Line(
              title: '重新连接',
              sub: retry,
              trailing: Pill(label: '重试', kind: PillKind.dark, height: 32, fontSize: 13, onTap: c.retry),
            ),
        ]),
        _Section(children: [
          _Line(title: '这台手机', trailing: _value(p?.device.name ?? '')),
          _Line(title: '平台', trailing: _value(p?.device.platform == 'ios' ? 'iOS' : 'Android')),
          _Line(
            title: '解除配对',
            sub: '这台手机不再收她的消息，本机的对话记录也会清掉',
            trailing: Pill(label: '解除', danger: true, height: 32, fontSize: 13, onTap: () => _unpair(context)),
          ),
        ]),
      ],
    );
  }

  Future<void> _unpair(BuildContext context) async {
    final c = PaScope.read(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Pa.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('解除配对？', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        content: const Text(
          '这台手机会忘掉令牌，清掉本机的对话记录。\n主机那边也要删掉这台设备（在电脑上运行 pa-app-pair revoke），不然它还认这台手机。',
          style: TextStyle(fontSize: 14, height: 1.5, color: Pa.muted),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消', style: TextStyle(color: Pa.muted))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('解除', style: TextStyle(color: Pa.danger))),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    await c.unpair();
  }
}
