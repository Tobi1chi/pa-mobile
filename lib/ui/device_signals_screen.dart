// Manual, low-detail summaries use the original Android consent settings.
// These choices never grant a program permission to read the full entity.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'pa_selectors.dart';
import 'widgets/common.dart';

const _channel = MethodChannel('dev.paopen.pa_mobile/signals');
const _sources = {
  'notifications': ('通知条数', '从开启时起在本机计数，只发送今天的条数，关闭后清零。'),
  'location': ('粗略位置', '仅发送最近 10 分钟内的位置，精度约 1 公里。'),
  'steps': ('新增步数', '首次采样记录起点，以后只发送两次采样间的新增步数。'),
  'usage': ('屏幕使用时长', '仅发送今日应用使用总分钟数，省略应用名称。'),
};

Future<Map<Object?, Object?>> _status() async =>
    await _channel.invokeMapMethod<Object?, Object?>('status') ?? const {};

class PhoneSummaryEntry extends StatefulWidget {
  const PhoneSummaryEntry({super.key, required this.open});
  final Future<void> Function(Widget) open;

  @override
  State<PhoneSummaryEntry> createState() => _PhoneSummaryEntryState();
}

class _PhoneSummaryEntryState extends State<PhoneSummaryEntry> {
  String? _selected;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final status = await _status();
    final names = [
      for (final e in _sources.entries)
        if ((status[e.key] as Map?)?['enabled'] == true) e.value.$1,
    ];
    if (mounted) setState(() => _selected = names.isEmpty ? null : names.join('、'));
  }

  @override
  Widget build(BuildContext context) {
    return RowGroup(children: [
      PaRow(
        title: '手动发送摘要',
        subtitle: _selected == null ? '自行选择要发送的信息' : '已选 $_selected',
        disc: (PaIcons.sync, Disc.grey),
        onTap: () async {
          await widget.open(const _PhoneSummaryScreen());
          if (mounted) await _refresh();
        },
      ),
    ]);
  }
}

class _PhoneSummaryScreen extends StatefulWidget {
  const _PhoneSummaryScreen();
  @override
  State<_PhoneSummaryScreen> createState() => _PhoneSummaryScreenState();
}

class _PhoneSummaryScreenState extends State<_PhoneSummaryScreen> with WidgetsBindingObserver {
  Map<Object?, Object?> _choices = const {};
  bool _busy = false;
  String? _result;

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
    if (state == AppLifecycleState.resumed && !_busy) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final status = await _status();
    if (mounted) setState(() => _choices = status);
  }

  Future<void> _toggle(String source, bool enabled) async {
    setState(() {
      _busy = true;
      _result = null;
    });
    try {
      await _channel.invokeMethod<void>('configure', {'source': source, 'enabled': enabled});
      await _refresh();
    } on PlatformException {
      _result = '无法打开授权页面，请在系统设置中检查。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send(List<String> selected) async {
    final c = PaScope.read(context);
    final identity = c.pairing;
    if (_busy || !c.isOnline || identity?.remote == null) return;
    setState(() {
      _busy = true;
      _result = null;
    });
    var sent = 0;
    final skipped = <String>[];
    final failed = <String>[];
    for (final source in selected) {
      if (!mounted || !identical(c.pairing, identity)) return;
      final name = _sources[source]!.$1;
      try {
        final sample = await _channel.invokeMapMethod<String, Object?>('sample', source);
        if (!mounted || !identical(c.pairing, identity)) return;
        if (sample == null) {
          skipped.add(name);
          continue;
        }
        await c.mobileData('/pa-app/mobile/sense', values: {'source': source, ...sample});
        if (!identical(c.pairing, identity)) return;
        await _channel.invokeMethod<void>('ack', {'source': source, 'id': sample['id']});
        sent++;
      } on Exception {
        failed.add(name);
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = [
        '已发送 $sent 项',
        if (skipped.isNotEmpty) '${skipped.join('、')} 暂无新数据',
        if (failed.isNotEmpty) '${failed.join('、')} 发送未确认，请重试',
      ].join('。');
    });
  }

  Widget _row(String source, String name, String text) {
    final state = _choices[source] as Map?;
    final on = state?['enabled'] == true;
    final supported = state?['supported'] == true;
    final waiting = on && state?['allowed'] != true;
    return PaRow(
      title: name,
      subtitle: !supported ? '设备不支持' : waiting ? '尚未授权，点此继续' : text,
      onTap: waiting && supported && !_busy ? () => _toggle(source, true) : null,
      chevron: false,
      trailing: PaSwitch(
        value: on,
        label: name,
        onChanged: _busy || !supported && !on ? null : (v) => _toggle(source, v),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = [
      for (final source in _sources.keys)
        if (_choices[source] case {'enabled': true, 'allowed': true, 'supported': true}) source,
    ];
    return PaSubPage(
      title: '手动发送摘要',
      subtitle: '仅在点发送时上传',
      children: [
        const SectionLabel('选择会保留。这里的开关只用于手动发送，不会授予自动化读取权限。'),
        if (_choices.isNotEmpty)
          RowGroup(children: [for (final e in _sources.entries) _row(e.key, e.value.$1, e.value.$2)])
        else
          const Center(child: CircularProgressIndicator()),
        PaSelector<bool>(
          selector: (c) => c.isOnline && c.pairing?.remote != null,
          builder: (context, online, _) => PaButton(
            !online ? '连接主机后可发送' : selected.isEmpty ? '请选择并授权' : '发送 ${selected.length} 项',
            kind: BtnKind.primary,
            busy: _busy,
            onTap: !online || _busy || selected.isEmpty ? null : () => _send(selected),
          ),
        ),
        if (_result != null) SectionLabel(_result!),
      ],
    );
  }
}
