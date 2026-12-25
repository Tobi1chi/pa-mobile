// 设置首页 (NewSetHome), 通知与来电 (NewSettings) and 连接与配对.
//
// 勿扰、急事名单、早报和备选通道 live on the host. 勿扰 can be changed from
// here; the others show what the host has shared (meta `host.*`) and otherwise
// point to the computer.

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../net/connection.dart';
import '../state/host_settings.dart';
import '../state/pa_controller.dart';
import 'app.dart';
import 'edge_screen.dart';
import 'transfers_screen.dart';
import 'format.dart';
import 'memory_screen.dart';
import 'menu_sheet.dart';
import 'pa_selectors.dart';
import 'personal_settings_screen.dart';
import 'quick_settings.dart';
import 'theme.dart';
import 'widgets/common.dart';

const appVersion = 'v0.1';

void _hostOwned(BuildContext context) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(const SnackBar(content: Text('这项在电脑上的 PA 设置里改')));

/// Null until this host has reported it.
String? _quietHours(PaController c) => c.hostSettings?.quietLabel(clock.now());

const callFrequencies = ['不打', '少', '适中', '多'];
const _frequencyNotes = ['她不会主动打来', '约一周 1 次', '约一周 2–3 次', '差不多每天一次'];

int callFrequency(PaController c) => int.tryParse(c.store.meta('ui.call-frequency') ?? '') ?? 2;

// ---------------------------------------------------------------------------
// 设置首页

class SettingsHomeScreen extends StatelessWidget {
  const SettingsHomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    final android = c.androidSync != null;
    final remote = c.pairing?.remote != null;
    return PaSelector<(String, String, String, String, int?, bool)>(
      selector: (c) => (
        switch (_quietHours(c)) {
          final q? when q != '关' => '勿扰 · $q',
          _ => '想你来电 · ${callFrequencies[callFrequency(c)]}',
        },
        '${{for (final k in ['4', 'gentle', '3']) c.store.meta('ui.sound.$k') ?? k}.length} 种铃声',
        switch (c.store.meta('ui.display')) { '0' => '浅色', '1' => '深色', _ => '跟随系统' },
        connectionSummary(c),
        (c.cachedMobileData('memory.summary')?['count'] as num?)?.toInt(),
        c.openRayneo.port != null,
      ),
      builder: (context, v, _) {
        final (notify, sounds, look, conn, memories, rayneo) = v;
        return PaSubPage(
          title: '设置',
          subtitle: '照你的习惯来',
          children: [
            RowGroup(children: [
              PaRow(
                title: '通知与来电',
                disc: (PaIcons.bell, Disc.purple),
                value: notify,
                onTap: () => pushPage(context, const NotifySettingsScreen()),
              ),
              if (android)
                PaRow(
                  title: '声音',
                  disc: (PaIcons.speaker, Disc.orange),
                  value: sounds,
                  onTap: () => pushPage(context, const SoundScreen()),
                ),
              PaRow(
                title: '外观',
                disc: (PaIcons.palette, Disc.pink),
                value: look,
                onTap: () => pushPage(context, const AppearanceScreen()),
              ),
            ]),
            RowGroup(children: [
              PaRow(
                title: '连接与配对',
                disc: (PaIcons.link, Disc.green),
                value: conn,
                onTap: () => pushPage(context, const DeviceScreen()),
              ),
              if (android)
                PaRow(
                  title: '扩展',
                  disc: (PaIcons.puzzle, Disc.indigo),
                  value: rayneo ? '1 个' : '未添加',
                  onTap: () => pushPage(context, const ExtensionsScreen()),
                ),
            ]),
            RowGroup(children: [
              if (remote && c.nativeActive)
                PaRow(
                  title: '文件传输',
                  disc: (PaIcons.file, Disc.grey),
                  subtitle: '传输进度、设备连接与授权',
                  onTap: () => pushPage(context, const TransfersScreen()),
                ),
              if (android && remote)
                PaRow(
                  title: '感知与自动化',
                  disc: (PaIcons.phoneDevice, Disc.indigo),
                  subtitle: '手机权限、程序和执行记录',
                  onTap: () => pushPage(context, EdgeScreen(c.edge!)),
                ),
              if (remote)
                PaRow(
                  title: '隐私与记忆',
                  disc: (PaIcons.sparkle, Disc.grey),
                  value: memories == null ? null : '记住 $memories 件',
                  onTap: () => pushPage(context, const MemoryScreen()),
                ),
              PaRow(title: '关于', disc: (PaIcons.info, Disc.grey), value: appVersion, chevron: false),
            ]),
          ],
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// 通知与来电

class NotifySettingsScreen extends StatefulWidget {
  const NotifySettingsScreen({super.key});
  @override
  State<NotifySettingsScreen> createState() => _NotifySettingsScreenState();
}

class _NotifySettingsScreenState extends State<NotifySettingsScreen> with WidgetsBindingObserver {
  bool? _enabled;
  bool? _fullScreen;
  bool _loaded = false;
  static const _settings = MethodChannel('dev.paopen.pa_mobile/settings');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    unawaited(_loadHostSettings());
  }

  Future<void> _loadHostSettings() async {
    final c = PaScope.read(context);
    if (c.pairing?.remote == null || !c.isOnline) return;
    try {
      await c.loadHostSettings();
    } on Exception {
      // The last known value, or a pointer to the computer, stays on screen.
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final controller = PaScope.read(context);
    final ok = await controller.notifier.enabled();
    final fullScreen = controller.androidSync == null
        ? null
        : await _settings.invokeMethod<bool>('fullScreenAllowed');
    if (!mounted) return;
    setState(() {
      _enabled = ok;
      _fullScreen = fullScreen;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final c = PaScope.of(context);
    final p = c.prefs;
    final quiet = _quietHours(c);
    final meeting = c.store.meta('host.meetingQuiet');
    final urgent = _list(c.store.meta('host.urgentList'));
    final briefing = c.store.meta('host.briefing');
    final freq = callFrequency(c);
    return PaSubPage(
      title: '通知与来电',
      subtitle: '这台手机',
      children: [
        RowGroup(children: [
          PaRow(
            title: '通知权限',
            subtitle: switch (_enabled) {
              true => '已允许，可在系统设置中检查各类通知。',
              false => '未允许。若申请后仍未开启，请点此检查系统设置。',
              null => '正在读取系统设置',
            },
            onTap: c.androidSync == null ? null : () => _settings.invokeMethod<void>('notificationSettings'),
            trailing: _enabled != false
                ? null
                : PaButton('允许', kind: BtnKind.primary, height: 32, largeTarget: true, fontSize: 13, onTap: () async {
                    await c.requestNotificationPermission();
                    if (mounted) await _refresh();
                  }),
          ),
          if (c.androidSync != null) const _BatteryOptimization(),
          if (c.androidSync != null)
            PaRow(
              title: '全屏来电',
              subtitle: switch (_fullScreen) {
                true => _enabled == false ? '已允许全屏显示，还需开启通知权限。' : '已允许在锁屏时显示来电。',
                false => '未允许，点此在系统设置中开启。',
                null => _loaded ? '系统未提供全屏权限状态，可查看通知设置。' : '正在读取系统设置',
              },
              onTap: () => _settings.invokeMethod<void>('fullScreenSettings'),
            ),
        ]),
        const SectionLabel('提醒偏好'),
        RowGroup(children: [
          PaRow(
            title: '勿扰',
            value: quiet ?? '在电脑上设置',
            minHeight: 52,
            chevron: quiet != null,
            onTap: () => quiet == null ? _hostOwned(context) : showQuickSettings(context, QuickCommand.quiet),
          ),
          PaRow(
            title: '开会时也算勿扰',
            minHeight: 52,
            value: meeting == null ? '在电脑上设置' : null,
            trailing: meeting == null ? null : PaSwitch(value: meeting == 'true', label: '开会时也算勿扰'),
            chevron: false,
            onTap: () => _hostOwned(context),
          ),
        ]),
        PaCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              IconDisc(PaIcons.phone, fg: Disc.red.$1, bg: Disc.red.$2, size: 32),
              const SizedBox(width: 10),
              Expanded(child: Text('急事来电', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: t.ink))),
              Text('勿扰时也放行', style: TextStyle(fontSize: 13, color: t.muted)),
            ]),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final who in urgent) _Chip(who),
              _Chip('+ 添加', dashed: true, onTap: () => _hostOwned(context)),
            ]),
          ]),
        ),
        PaCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              IconDisc(PaIcons.heart, fg: Disc.pink.$1, bg: Disc.pink.$2, size: 32),
              const SizedBox(width: 10),
              Text('想你来电', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: t.ink)),
            ]),
            const SizedBox(height: 12),
            Segmented(
              label: '想你来电的频率',
              options: callFrequencies,
              selected: freq,
              onSelect: (i) => c.setUiPreference('call-frequency', '$i'),
            ),
            const SizedBox(height: 12),
            Text(_frequencyNotes[freq], style: TextStyle(fontSize: 12, color: t.muted)),
            const SizedBox(height: 6),
            Divider(height: 1, thickness: 1, color: t.divider),
            SizedBox(
              height: 50,
              child: Row(children: [
                Expanded(child: Text('这几天别打', style: TextStyle(fontSize: 15, color: t.ink))),
                PaSwitch(
                  label: '这几天别打',
                  value: c.gentleCallsPaused,
                  onChanged: freq == 0
                      ? null
                      : (on) => c.setUiPreference(
                            'pause-gentle-until',
                            on ? DateTime.now().add(const Duration(days: 3)).toUtc().toIso8601String() : null,
                          ),
                ),
              ]),
            ),
          ]),
        ),
        RowGroup(children: [
          PaRow(
            title: '早报',
            value: briefing == null ? '在电脑上设置' : '$briefing · 定时汇报',
            minHeight: 50,
            chevron: false,
            onTap: () => _hostOwned(context),
          ),
          PaRow(
            title: '备选通道',
            value: c.store.meta('agent.fallbackChannel') ?? '未确认',
            minHeight: 50,
            chevron: false,
            onTap: () => _hostOwned(context),
          ),
        ]),
        const SectionLabel('消息类型'),
        RowGroup(children: [
          PaRow(
            title: '通知',
            subtitle: '2 档 · 不响，进通知栏',
            trailing: PaSwitch(value: p.silent, label: '通知', onChanged: (v) => c.setPrefs(p.copyWith(silent: v))),
          ),
          PaRow(
            title: '提醒',
            subtitle: '3 档 · 响一声',
            trailing: PaSwitch(value: p.ring, label: '提醒', onChanged: (v) => c.setPrefs(p.copyWith(ring: v))),
          ),
          PaRow(
            title: '紧急',
            subtitle: '4 档 · 全屏来电，关掉就只响铃',
            trailing: PaSwitch(value: p.call, label: '紧急', onChanged: (v) => c.setPrefs(p.copyWith(call: v))),
          ),
        ]),
      ],
    );
  }

  static List<String> _list(String? raw) {
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).whereType<String>().toList();
    } on FormatException {
      return const [];
    }
  }
}

class _Chip extends StatelessWidget {
  const _Chip(this.text, {this.dashed = false, this.onTap});
  final String text;
  final bool dashed;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final chip = Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: dashed ? null : t.fill,
        borderRadius: BorderRadius.circular(15),
        border: dashed ? Border.all(color: const Color(0xFFC9C8D6)) : null,
      ),
      child: Center(widthFactor: 1, child: Text(text, style: TextStyle(fontSize: 13, color: dashed ? t.muted : t.ink))),
    );
    return onTap == null ? chip : Pressable(onTap: onTap, child: chip);
  }
}

class _BatteryOptimization extends StatefulWidget {
  const _BatteryOptimization();

  @override
  State<_BatteryOptimization> createState() => _BatteryOptimizationState();
}

class _BatteryOptimizationState extends State<_BatteryOptimization> with WidgetsBindingObserver {
  late final _sync = PaScope.read(context).androidSync!;
  bool? _exempt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  Future<void> _refresh() async {
    final exempt = await _sync.batteryExempt();
    if (mounted && _exempt != exempt) setState(() => _exempt = exempt);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PaRow(
      title: '电池优化',
      subtitle: switch (_exempt) {
        true => '已豁免系统电池优化。若仍断联，请检查手机的后台运行和自启动限制。',
        false => '系统可能延迟锁屏消息。若常断联，可在列表中为 PA 关闭电池优化，可能增加耗电。',
        null => '正在读取系统设置',
      },
      onTap: _sync.openBatterySettings,
    );
  }
}

// ---------------------------------------------------------------------------
// 连接与配对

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
    return PaSubPage(
      title: '连接与配对',
      subtitle: c.isOnline ? '和${hostLabel(c)} 连着' : '现在连不上',
      subtitleColor: c.isOnline ? null : const Color(0xFF76768A),
      variant: c.isOffline ? Backdrop.offline : Backdrop.primary,
      children: [
        RowGroup(children: [
          PaRow(
            title: '状态',
            disc: (c.isOnline ? PaIcons.link : PaIcons.wifiOff, c.isOnline ? Disc.green : Disc.grey),
            value: connectionSummary(c),
          ),
          if (c.offlineSince != null)
            PaRow(title: '断开了', value: duration(DateTime.now().difference(c.offlineSince!))),
          if (p != null)
            PaRow(
              title: '主机',
              subtitle: _reveal ? '${p.baseUrl}' : '点一下显示完整地址',
              value: _reveal ? null : maskHost(p.baseUrl),
              chevron: false,
              onTap: () => setState(() => _reveal = !_reveal),
            ),
          PaRow(title: '通道', value: p?.remote != null ? 'PA Remote' : '局域网 / Tailscale'),
          if (c.nativeActive) ...[
            PaRow(title: '本机已收到', value: c.store.lastSeq == 0 ? '暂无消息' : '序号 ${c.store.lastSeq}'),
            PaRow(title: '等待主机确认', value: '${c.store.outbox.length} 条'),
          ],
          if (!c.isOnline)
            PaRow(
              title: '重新连接',
              subtitle: retry,
              trailing: PaButton('重试', kind: BtnKind.primary, height: 32, fontSize: 13, onTap: c.retry),
            ),
        ]),
        RowGroup(children: [
          PaRow(title: '这台手机', value: p?.device.name ?? ''),
          PaRow(title: '平台', value: p?.device.platform == 'ios' ? 'iOS' : 'Android'),
        ]),
        RowGroup(children: [
          PaRow(
            title: '解除配对',
            titleStyle: PaText.body.copyWith(color: PaTokens.of(context).danger),
            subtitle: '这台手机不再收她的消息，本机的对话记录也会清掉',
            onTap: () => _unpair(context),
          ),
        ]),
      ],
    );
  }

  Future<void> _unpair(BuildContext context) async {
    final c = PaScope.read(context);
    final t = PaTokens.of(context);
    final unsent = c.store.outbox.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('解除配对？', style: PaText.name.copyWith(color: t.ink)),
        content: Text(
          '${unsent > 0 ? '还有 $unsent 条消息或操作未确认送达，建议等同步完成。\n\n' : ''}'
          '解除后会清除本机配对、对话和待发送队列，并停用本次配对的程序和自动化。重新扫码不会恢复这些内容。\n\n如需撤销主机授权，请在主机设备管理中移除此手机。',
          style: PaText.caption.copyWith(color: t.muted, height: 1.5),
        ),
        actions: [
          PaButton('取消', kind: BtnKind.text, fg: t.muted, onTap: () => Navigator.pop(ctx, false)),
          PaButton('解除', kind: BtnKind.text, fg: t.danger, onTap: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    await c.unpair();
  }
}
