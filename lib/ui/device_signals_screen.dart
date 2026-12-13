// 手机上采集 (NewSetMemory): only what the phone itself collects. Sources the
// host connects (mail, calendar) are not listed here. Android only.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../state/pa_controller.dart';
import 'app.dart';
import 'theme.dart';
import 'widgets/common.dart';

const _channel = MethodChannel('dev.paopen.pa_mobile/signals');

const _sources = <(String, String, PaIconData)>[
  ('notifications', '通知', PaIcons.bell),
  ('location', '位置', PaIcons.pin),
  ('steps', '运动与步数', PaIcons.walk),
  ('usage', '屏幕使用', PaIcons.phoneDevice),
];

/// Sends one fresh sample per enabled + allowed source to the host.
/// Returns how many were delivered. Silent on failure: the next sync retries.
Future<int> uploadPhoneSignals(PaController c) async {
  if (c.androidSync == null || !c.isOnline || c.pairing?.remote == null) return 0;
  final identity = c.pairing;
  final status = await _channel.invokeMapMethod<Object?, Object?>('status') ?? const {};
  var sent = 0;
  for (final (source, _, _) in _sources) {
    final state = status[source] as Map?;
    if (state?['enabled'] != true || state?['allowed'] != true) continue;
    try {
      final sample = await _channel.invokeMapMethod<String, Object?>('sample', source);
      if (sample == null || !identical(c.pairing, identity)) continue;
      await c.mobileData('/pa-app/mobile/sense', values: {'source': source, ...sample});
      await _channel.invokeMethod<void>('ack', {'source': source, 'id': sample['id']});
      sent++;
    } on Exception {
      // Kept on the phone; acked only once delivered.
    }
  }
  return sent;
}

class PhoneSignalsGrid extends StatefulWidget {
  const PhoneSignalsGrid({super.key});
  @override
  State<PhoneSignalsGrid> createState() => _PhoneSignalsGridState();
}

class _PhoneSignalsGridState extends State<PhoneSignalsGrid> with WidgetsBindingObserver {
  Map<Object?, Object?> _status = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final status = await _channel.invokeMapMethod<Object?, Object?>('status') ?? const {};
      if (mounted) setState(() => _status = status);
    } on MissingPluginException {
      // Not on a device with the signals plugin.
    }
  }

  Future<void> _toggle(String source, bool enabled) async {
    await _channel.invokeMethod<void>('configure', {'source': source, 'enabled': enabled});
    await _refresh();
    if (enabled && mounted) unawaited(uploadPhoneSignals(PaScope.read(context)));
  }

  @override
  Widget build(BuildContext context) {
    return PaCard(
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(builder: (context, box) {
        final w = (box.maxWidth - 8) / 2;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (source, label, icon) in _sources)
            SizedBox(
              width: w,
              child: _SignalTile(
                label: label,
                icon: icon,
                on: (_status[source] as Map?)?['enabled'] == true,
                waiting: (_status[source] as Map?)?['enabled'] == true && (_status[source] as Map?)?['allowed'] != true,
                supported: (_status[source] as Map?)?['supported'] == true,
                onTap: (v) => _toggle(source, v),
              ),
            ),
        ]);
      }),
    );
  }
}

class _SignalTile extends StatelessWidget {
  const _SignalTile({
    required this.label,
    required this.icon,
    required this.on,
    required this.waiting,
    required this.supported,
    required this.onTap,
  });
  final String label;
  final PaIconData icon;
  final bool on;
  final bool waiting;
  final bool supported;
  final ValueChanged<bool> onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final ink = t.isDark ? t.fill : t.ink;
    final state = !supported ? '不可用' : (waiting ? '待授权' : (on ? '开' : '关'));
    return Semantics(
      button: true,
      toggled: on,
      label: '$label，$state',
      excludeSemantics: true,
      child: Pressable(
        onTap: supported ? () => onTap(!on) : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: on ? ink : t.card,
            borderRadius: BorderRadius.circular(16),
            border: on ? null : Border.all(color: t.isDark ? t.hairline : const Color(0xFFE6E6EE)),
            boxShadow: on ? const [BoxShadow(color: Color(0x2E15161E), blurRadius: 14, offset: Offset(0, 6))] : const [],
          ),
          child: Opacity(
            opacity: supported ? 1 : .45,
            child: Row(children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: on ? Colors.white.withValues(alpha: .14) : t.fill,
                ),
                child: Center(child: PaIcon(icon, size: 16, color: on ? Colors.white : t.muted)),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w500, color: on ? Colors.white : t.text2)),
              ),
              Text(state, style: TextStyle(fontSize: 12, color: on ? Colors.white70 : t.muted)),
            ]),
          ),
        ),
      ),
    );
  }
}
