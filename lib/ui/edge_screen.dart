import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../state/edge_sync.dart';
import 'device_signals_screen.dart';
import 'format.dart';
import 'menu_sheet.dart';
import 'theme.dart';
import 'widgets/common.dart';

part 'edge_reading.dart';

const _names = {
  'runtime': '在这台手机上运行',
  'watch': '自动化',
  'script': '运行程序',
  'files': '程序文件',
  'sqlite': '本地数据库',
  'storage': '保存程序状态',
  'http': '联网请求',
  'report': '同步感知结果',
  'wake': '唤醒助理',
  'background_location': '后台定位',
  'phone.battery': '电池',
  'phone.charging': '充电状态',
  'phone.screen': '屏幕',
  'phone.locked': '锁屏状态',
  'phone.network': '网络',
  'phone.wifi': '无线局域网',
  'phone.bluetooth': '蓝牙',
  'phone.volume': '当前音量',
  'phone.audio_output': '声音输出设备',
  'phone.dnd': '勿扰状态',
  'phone.storage': '存储空间',
  'phone.timezone': '时区',
  'phone.notifications': '读取通知内容',
  'phone.live_activities': '行程与实时状态',
  'phone.app_usage': '应用使用时间',
  'phone.foreground_app': '当前应用',
  'phone.screen_time': '屏幕使用时间',
  'phone.steps': '步数',
  'phone.activity': '运动状态',
  'phone.location': '位置',
  'phone.notify': '发布通知',
  'phone.dismiss_notification': '移除通知',
  'phone.vibrate': '振动',
  'phone.speak': '朗读',
  'phone.play_audio': '播放声音',
  'phone.set_volume': '调整音量',
  'phone.set_brightness': '调整亮度',
  'phone.flashlight': '手电筒',
  'phone.open_app': '打开应用',
  'phone.open_url': '打开链接',
  'phone.media_control': '控制媒体',
  'phone.set_dnd': '设置勿扰',
  'phone.sensor.light': '环境光',
  'phone.sensor.gyroscope': '陀螺仪',
  'phone.sensor.accelerometer': '加速度计',
  'phone.sensor.pressure': '气压',
  'phone.sensor.gravity': '重力',
  'phone.sensor.magnetic': '磁场',
  'phone.sensor.proximity': '距离',
  'phone.sensor.rotation': '旋转向量',
  'phone.sensor.temperature': '温度',
  'phone.sensor.humidity': '湿度',
  'phone.sensor.linear_acceleration': '线性加速度',
  'phone.sensor.game_rotation': '游戏旋转向量',
  'phone.sensor.geomagnetic_rotation': '地磁旋转向量',
};

String _name(String id) => _names[id] ?? id;
String _when(Object? at) =>
    at is int && at > 0 ? dayTimeLabel(DateTime.fromMillisecondsSinceEpoch(at), DateTime.now()) : '暂无记录';
String _pretty(Object? value) => value is String ? value : const JsonEncoder.withIndent('  ').convert(value);
List<EdgeMap> _rows(Object? value) => (value as List? ?? []).whereType<EdgeMap>().toList();
String _error(Exception e) => e is PlatformException
    ? switch (e.code) {
        'permission_denied' => '请先开启相应权限',
        'foreground_required' => '请在应用前台重试',
        'location_required' => '请先允许读取位置',
        'location_off' => '请先打开手机定位',
        'location_stale' || 'no_location' => '暂时没有近期位置，稍后再试',
        'listener_unavailable' => '系统还没有把通知交给 PA，正在重新连接',
        'ssid_unavailable' => '暂时无法获取 Wi-Fi 名称，请检查定位与权限',
        'activity_pending' || 'activity_stale' => '正在等待新的运动记录',
        'sensor_timeout' => '这次没有采到数据，请稍后重试',
        'unsupported' => '这台设备不支持此操作',
        _ => '操作未完成 · ${e.message ?? e.code}',
      }
    : '无法连接手机感知组件';

enum _Page { home, grants, states, script, watch }

class EdgeScreen extends StatefulWidget {
  const EdgeScreen(this.edge, {super.key}) : _page = _Page.home;
  const EdgeScreen._(this.edge, this._page);

  final EdgeSync edge;
  final _Page _page;
  @override
  State<EdgeScreen> createState() => _EdgeScreenState();
}

class _EdgeScreenState extends State<EdgeScreen> with WidgetsBindingObserver {
  EdgeMap? _status;
  List<EdgeMap> _items = [];
  String? _failure;
  bool _busy = false;
  Timer? _timer;

  String get _tool => widget._page.name;
  bool get _programs => widget._page == _Page.script || widget._page == _Page.watch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _timer?.cancel();
    if (state == AppLifecycleState.resumed && !_busy && ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_refresh());
    }
  }

  int _loading = 0;
  Future<void> _refresh() async {
    _timer?.cancel();
    final gen = ++_loading;
    try {
      final current = await widget.edge.status();
      final items = _programs && current['bound'] == true
          ? _rows(await widget.edge.command({'tool': _tool, 'action': 'list'}))
          : <EdgeMap>[];
      if (!mounted || gen != _loading) return;
      setState(() {
        _status = current;
        _items = items;
        _failure = null;
      });
      if (current['enabled'] == true &&
          (widget._page == _Page.home || widget._page == _Page.states) &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _timer = Timer(const Duration(seconds: 30), () {
          if (mounted && !_busy && ModalRoute.of(context)?.isCurrent == true) unawaited(_refresh());
        });
      }
    } on Exception catch (e) {
      if (mounted && gen == _loading) setState(() => _failure = _error(e));
    }
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Exception catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_error(e))));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _refresh();
      }
    }
  }

  Future<void> _open(Widget page) async {
    _timer?.cancel();
    await pushPage(context, page);
    if (mounted) await _refresh();
  }

  Future<void> _show(String title, Object? value) async {
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 0, 22, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              Text(title, style: PaText.body.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              SelectableText(_pretty(value), style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grant(EdgeMap item) {
    final id = item['id'] as String;
    final enabled = item['enabled'] == true;
    final needsSystem = enabled && item['allowed'] != true;
    final supported = item['supported'] != false;
    final description = switch (id) {
      'runtime' => '暂停会停止自动任务与同步，保留权限选择。仍可手动发送摘要。',
      'http' => '程序可将它读取的数据发送到外部网站。',
      'phone.notifications' => '包括私信、验证码，以及打车、车票、航班、导航等实时状态。',
      'script' => '允许主机在已授权范围内下发和运行代码。',
      'watch' => '允许主机设置触发条件和本地动作。',
      'wake' => '自动化可上报事件并唤醒主机上的助理。',
      'report' => '程序可将选定的结果发回主机。',
      _ => null,
    };
    void change(bool value) => unawaited(_perform(() => widget.edge.grant(id, value)));
    return PaRow(
      title: _name(id),
      subtitle: !supported
          ? '设备不支持'
          : needsSystem
          ? '还需要系统授权，点此继续'
          : description,
      onTap: needsSystem && supported && !_busy ? () => change(true) : null,
      chevron: false,
      trailing: PaSwitch(value: enabled, label: _name(id), onChanged: _busy || !supported && !enabled ? null : change),
    );
  }

  List<Widget> _body(EdgeMap data) {
    if (data['bound'] != true) return [const PaCard(child: Text('请先用 PA Remote 配对主机。'))];
    final grants = _rows(data['permissions']);
    final states = _rows(data['states']);
    final services = (data['services'] as List? ?? []).cast<String>();
    final enabled = data['enabled'] == true;
    switch (widget._page) {
      case _Page.home:
        final waiting = data['notificationsWaiting'] == true;
        // The listener has its own card, and its last error can outlive the problem.
        final last = data['lastError'];
        final problem = widget.edge.error ?? (last == 'listener_unavailable' ? null : last);
        return [
          RowGroup(
            children: [
              _grant({'id': 'runtime', 'enabled': enabled, 'allowed': true}),
              PaRow(title: '最近同步', subtitle: _when(data['lastSync']), value: '${data['pending'] ?? 0} 条待发'),
            ],
          ),
          if (enabled && problem != null && problem != '') PaCard(child: Text('$problem')),
          if (enabled && waiting)
            const PaCard(
              child: Text(
                '已授权读取通知，但系统还没有接通，暂时收不到通知。PA 会自动重连。'
                '如果几分钟后仍是这样，请在系统设置里允许 PA 自启动，再重启手机。',
              ),
            ),
          RowGroup(
            children: [
              PaRow(
                title: '权限管理',
                disc: (PaIcons.gear, Disc.indigo),
                subtitle: '按项允许读取、执行和联网',
                onTap: () => _open(EdgeScreen._(widget.edge, _Page.grants)),
              ),
              PaRow(
                title: '感知记录',
                disc: (PaIcons.phoneDevice, Disc.green),
                value: enabled ? '${states.length} 项已记录' : '已暂停',
                onTap: () => _open(EdgeScreen._(widget.edge, _Page.states)),
              ),
            ],
          ),
          RowGroup(
            children: [
              PaRow(
                title: '自动化',
                disc: (PaIcons.clock, Disc.orange),
                subtitle: '触发条件、动作与记录',
                onTap: () => _open(EdgeScreen._(widget.edge, _Page.watch)),
              ),
              PaRow(
                title: '程序',
                disc: (PaIcons.puzzle, Disc.purple),
                subtitle: '查看源码、运行或回退版本',
                onTap: () => _open(EdgeScreen._(widget.edge, _Page.script)),
              ),
            ],
          ),
          const SectionLabel('手机离线时仍可执行已启用的本地任务。关闭某项权限后，依赖它的操作会停止。'),
        ];
      case _Page.grants:
        final groups = <String, List<Widget>>{};
        for (final grant in grants) {
          final id = grant['id'] as String;
          if (id == 'runtime') continue;
          final group = services.contains(id)
              ? '执行操作'
              : id.startsWith('phone.sensor.')
              ? '硬件传感器'
              : id.startsWith('phone.') || id == 'background_location'
              ? '读取手机信息'
              : '运行与通信';
          (groups[group] ??= []).add(_grant(grant));
        }
        return [
          for (final group in groups.entries) ...[SectionLabel(group.key), RowGroup(children: group.value)],
        ];
      case _Page.states:
        final values = {for (final s in states) s['entity'] as String: s};
        final readable = {
          for (final g in grants)
            if (g['enabled'] == true && g['allowed'] == true) g['id'],
        };
        final ids = {...values.keys, ...(data['entities'] as List? ?? []).cast<String>().where(readable.contains)};
        return [
          if (!enabled || ids.isEmpty)
            RowGroup(
              children: [
                PaRow(
                  title: enabled ? '还没有可读取的状态' : '感知已暂停',
                  subtitle: enabled ? '前往权限管理，选择允许读取的项目' : '返回上一页开启手机感知',
                  onTap: enabled ? _permissions : () => Navigator.maybePop(context),
                ),
              ],
            ),
          if (enabled && ids.isNotEmpty)
            RowGroup(children: [for (final id in ids) _readingRow(id, values[id], () => _entity(id, values[id]))]),
        ];
      case _Page.watch:
      case _Page.script:
        return [if (_items.isEmpty) _emptyPrograms(data, grants), for (final item in _items) _program(item, enabled)];
    }
  }

  void _permissions() => unawaited(_open(EdgeScreen._(widget.edge, _Page.grants)));

  Widget _emptyPrograms(EdgeMap data, List<EdgeMap> grants) {
    final active = data['enabled'] == true;
    final online = data['online'] == true;
    final allowed = grants.any((g) => g['id'] == _tool && g['enabled'] == true && g['allowed'] == true);
    final watch = _tool == 'watch';
    return RowGroup(
      children: [
        PaRow(
          title: watch ? '还没有自动化' : '还没有程序',
          subtitle: [
            active ? '本地运行中' : '本地已暂停',
            online ? '主机已连接' : '主机离线',
            allowed ? '${_name(_tool)}已授权' : '${_name(_tool)}未授权',
          ].join(' · '),
        ),
        if (!active)
          PaRow(title: '返回开启手机感知', onTap: () => Navigator.maybePop(context))
        else if (!allowed)
          PaRow(title: '前往权限管理', subtitle: '按需开启「${_name(_tool)}」', onTap: _permissions)
        else if (!online)
          PaRow(title: '连接主机后再试', subtitle: '检查网络后刷新连接状态', onTap: _refresh)
        else
          PaRow(
            title: '回到对话，请助理创建',
            subtitle: watch ? '例如「手机充满电时提醒我」。另需允许读取充电状态和发送提醒。' : '例如「写一个本地程序，把分钟换算成小时」。',
            onTap: () => Navigator.of(context).popUntil((r) => r.isFirst),
          ),
      ],
    );
  }

  Future<void> _entity(String id, EdgeMap? state) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              Text(_name(id), style: PaText.name),
              if (state != null) _ReadingDetail(id, state),
              if (id == 'phone.notifications') const SectionLabel('仅读取当前通知，不保存通知正文历史。'),
              if (!id.startsWith('derived.')) PaRow(title: '读取当前值', onTap: () => Navigator.pop(ctx, 'read')),
              if (id != 'phone.notifications') PaRow(title: '查看历史', onTap: () => Navigator.pop(ctx, 'history')),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    await _perform(() async {
      final result = await widget.edge.command({'tool': 'observe', 'action': action, 'entity': id});
      if (!mounted) return;
      final records = result is EdgeMap ? [result] : _rows(result);
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            itemCount: records.length + 1,
            separatorBuilder: (_, _) => const Divider(),
            itemBuilder: (_, i) => i == 0
                ? Column(
                    children: [
                      const SheetHandle(),
                      Text('${_name(id)} · ${action == 'read' ? '本次读取' : '历史变化'}', style: PaText.name),
                      if (records.isEmpty) const SectionLabel('还没有记录'),
                    ],
                  )
                : _ReadingDetail(id, records[i - 1], history: action == 'history'),
          ),
        ),
      );
    });
  }

  Widget _program(EdgeMap item, bool active) {
    final id = item['id'] as String;
    final enabled = item['enabled'] == true;
    Future<void> perform(String action) => _perform(() async {
      final result = await widget.edge.command({'tool': _tool, 'id': id, 'action': action});
      if (action == 'run' || action == 'read' || action == 'logs') {
        await _show(id, result is List && result.isEmpty ? '暂无执行记录' : result ?? '已执行');
      }
    });
    return RowGroup(
      children: [
        PaRow(
          title: id,
          subtitle:
              '第 ${item['version']} 版 · ${enabled
                  ? active
                        ? '已启用'
                        : '全局暂停'
                  : '已停用'}',
          trailing: PaSwitch(
            label: id,
            value: enabled,
            onChanged: _busy || !active && !enabled ? null : (on) => perform(on ? 'enable' : 'disable'),
          ),
        ),
        PaRow(title: _tool == 'watch' ? '触发与动作' : '查看源码', onTap: () => perform('read')),
        PaRow(title: '运行日志', onTap: () => perform('logs')),
        Wrap(
          spacing: 8,
          children: [
            TextButton(onPressed: active && enabled && !_busy ? () => perform('run') : null, child: const Text('运行一次')),
            TextButton(
              onPressed: !active || _busy
                  ? null
                  : () async {
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('回退到上一版本？'),
                          content: Text(id),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('回退')),
                          ],
                        ),
                      );
                      if (mounted && confirmed == true) await perform('rollback');
                    },
              child: const Text('回退版本'),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return PaSubPage(
      title: switch (widget._page) {
        _Page.home => '感知与自动化',
        _Page.grants => '权限管理',
        _Page.states => '感知记录',
        _Page.script => '程序',
        _Page.watch => '自动化',
      },
      subtitle: widget._page != _Page.home || status == null
          ? null
          : status['enabled'] != true
          ? '已暂停'
          : status['online'] == true
          ? '已连接'
          : '本地运行中',
      trailing: RoundButton(
        icon: PaIcons.sync,
        label: '刷新',
        onTap: () {
          widget.edge.request(refresh: true);
          _refresh();
        },
      ),
      children: [
        if (_failure != null) PaCard(child: Text(_failure!)),
        if (status != null)
          ..._body(status)
        else if (_failure == null)
          const Center(child: CircularProgressIndicator()),
        if (widget._page == _Page.home) PhoneSummaryEntry(open: _open),
      ],
    );
  }
}
