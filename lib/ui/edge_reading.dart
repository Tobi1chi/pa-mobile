part of 'edge_screen.dart';

const _sensorUnits = {
  'accelerometer': 'm/s²',
  'gravity': 'm/s²',
  'linear_acceleration': 'm/s²',
  'gyroscope': 'rad/s',
  'magnetic': 'μT',
  'light': 'lx',
  'proximity': 'cm',
  'pressure': 'hPa',
  'temperature': '°C',
  'humidity': '%',
};
const _outputs = {
  1: '听筒',
  2: '扬声器',
  3: '有线耳麦',
  4: '有线耳机',
  5: '模拟线路',
  6: '数字线路',
  7: '蓝牙耳麦',
  8: '蓝牙音频',
  9: 'HDMI',
  10: 'HDMI ARC',
  11: 'USB 音频',
  12: 'USB 配件',
  13: '底座',
  18: '通话',
  19: '辅助输出',
  22: 'USB 耳机',
  23: '助听器',
  24: '内置扬声器',
  26: '低功耗蓝牙耳机',
  27: '低功耗蓝牙音箱',
  29: 'HDMI eARC',
  30: '蓝牙广播',
};
String _number(num n) => n.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
String _elapsed(num ms) {
  final d = Duration(milliseconds: ms.toInt());
  if (d.inHours > 0) return '${d.inHours} 小时 ${d.inMinutes % 60} 分钟';
  return d.inMinutes > 0 ? '${d.inMinutes} 分钟' : '${d.inSeconds} 秒';
}

String _readingValue(String id, EdgeMap record, {bool detail = false}) {
  final value = record['state'];
  final a = record['attributes'] as Map? ?? const {};
  switch (id) {
    case 'phone.battery':
      return '$value%';
    case 'phone.charging':
      if (a['status'] == 5) return '已充满';
      return value == true ? '充电中' : '未充电';
    case 'phone.screen':
      return value == 'on' ? '亮屏' : '息屏';
    case 'phone.locked':
      return value == true ? '已锁定' : '已解锁';
    case 'phone.network':
      return const {'wifi': 'Wi-Fi', 'cellular': '移动网络', 'ethernet': '有线网络', 'vpn': 'VPN', 'offline': '离线'}[value] ??
          '其他网络';
    case 'phone.wifi':
      return value == 'disconnected'
          ? '未连接'
          : detail
          ? '$value'
          : '已连接';
    case 'phone.bluetooth':
      return value == true ? '已开启' : '已关闭';
    case 'phone.volume':
      return '媒体 ${(value as Map)['media']} 档';
    case 'phone.audio_output':
      final outputs = (value as List).map((type) => _outputs[type] ?? '其他音频设备').toSet();
      return outputs.isEmpty
          ? '无可用设备'
          : detail
          ? outputs.join('、')
          : '${value.length} 个可用输出';
    case 'phone.dnd':
      return const {1: '已关闭', 2: '仅优先事项', 3: '全部静音', 4: '仅闹钟'}[value] ?? '未知';
    case 'phone.storage':
      return '可用 ${_number((value as num) / 1e9)} GB';
    case 'phone.notifications':
      return '${(value as List).length} 条通知';
    case 'phone.live_activities':
      return (value as List).isEmpty ? '没有进行中的行程' : '${value.length} 项进行中';
    case 'phone.app_usage':
      return '${(value as Map).length} 个应用';
    case 'phone.foreground_app':
      return detail ? '$value' : '点开查看';
    case 'phone.screen_time':
      return '今日 ${_elapsed(value as num)}';
    case 'phone.steps':
      return '开机后 ${(value as num).toInt()} 步';
    case 'phone.activity':
      return const {
            'walking': '步行',
            'running': '跑步',
            'on_foot': '步行或跑步',
            'cycling': '骑行',
            'in_vehicle': '乘车',
            'still': '静止',
            'tilting': '倾斜',
          }[value] ??
          '未知';
    case 'phone.location':
      if (!detail) return '点开查看';
      final point = value as Map;
      return '纬度 ${point['latitude']}\n经度 ${point['longitude']}';
  }
  if (id.startsWith('derived.') && !detail) return '点开查看';
  final unit = _sensorUnits[id.split('.').last] ?? a['unit'];
  String scalar(Object? v) => v is num ? _number(v) : '$v';
  if (value is Map) return '${value.length} 个字段';
  if (value is List && !id.startsWith('phone.sensor.')) return '${value.length} 项';
  final label = value is List ? value.map(scalar).join(' / ') : scalar(value);
  return unit == null ? label : '$label $unit';
}

String _readingMeta(String id, EdgeMap record, {bool history = false}) {
  final derived = id.startsWith('derived.');
  final origin = derived ? '程序推断' : '手机观测';
  final at = record['at'];
  if (at is! int || at < 1) return '$origin · 时间未知';
  final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
  final expired =
      age.inMinutes >=
      switch (id) {
        'phone.activity' => 5,
        'phone.location' => 10,
        _ => 30,
      };
  return [origin, _when(at), if (!history && expired) '已过期'].join(' · ');
}

List<String> _extraValues(String id, EdgeMap record) {
  final a = record['attributes'] as Map? ?? const {};
  final state = record['state'];
  if (id.startsWith('derived.')) {
    return [
      '来源程序  ${record['source']}',
      if (state is Map)
        for (final e in state.entries) '${e.key}  ${e.value}',
      if (state is List) state.join('、'),
    ];
  }
  const health = {2: '正常', 3: '过热', 4: '失效', 5: '电压过高', 6: '异常', 7: '过冷'};
  const plugs = {1: '交流电', 2: 'USB', 4: '无线', 8: '底座'};
  const streams = {'ring': '铃声', 'alarm': '闹钟', 'notification': '通知', 'voice': '通话', 'system': '系统'};
  return [
    if (a['temperatureC'] != null) '电池温度  ${a['temperatureC']} °C',
    if (health[a['health']] != null) '电池健康  ${health[a['health']]}',
    if (plugs[a['plug']] != null) '供电方式  ${plugs[a['plug']]}',
    if (a['validated'] is bool && state != 'offline') a['validated'] == true ? '已验证互联网连接' : '互联网连接未验证',
    if (a['rssi'] != null) '信号强度  ${a['rssi']} dBm',
    if (a['frequency'] != null) '频率  ${a['frequency']} MHz',
    if (a['gatt'] is List) '已连接 ${(a['gatt'] as List).length} 台低功耗蓝牙设备',
    if (a['totalBytes'] is num) '总容量  ${_number(a['totalBytes'] / 1e9)} GB',
    if (a['confidence'] != null) '置信度  ${a['confidence']}%',
    if (id == 'phone.location' && a['accuracy'] != null) '定位精度  ±${a['accuracy']} 米',
    if (a['altitude'] != null) '海拔  ${a['altitude']} 米',
    if (a['speed'] != null) '速度  ${a['speed']} m/s',
    if (id == 'phone.volume' && state is Map)
      for (final e in streams.entries)
        if (state[e.key] != null) '${e.value}  ${state[e.key]} 档',
    if (id == 'phone.app_usage' && state is Map)
      for (final e in state.entries)
        if (e.value is num) '${e.key}  ${_elapsed(e.value)}',
    if (id == 'phone.notifications')
      for (final item in _rows(state)) '${item['app']} · ${_when(item['at'])}',
    if (id == 'phone.live_activities')
      for (final item in _rows(state))
        '${item['app']} · ${_when(item['at'])}\n${(item['lines'] as List? ?? const []).join('\n')}',
  ];
}

Widget _readingRow(String id, EdgeMap? record, VoidCallback tap) {
  final title = id == 'phone.notifications' ? '当前通知' : _name(id);
  if (record == null) return PaRow(title: title, subtitle: '尚未读取 · 点开按需获取', onTap: tap);
  return PaRow(
    title: title,
    subtitle: _readingMeta(id, record),
    trailing: Builder(
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .34),
        child: Text(
          _readingValue(id, record),
          textAlign: TextAlign.end,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: PaText.button.copyWith(color: PaTokens.of(context).accent),
        ),
      ),
    ),
    onTap: tap,
  );
}

class _ReadingDetail extends StatelessWidget {
  const _ReadingDetail(this.id, this.record, {this.history = false});
  final String id;
  final EdgeMap record;
  final bool history;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Text(_readingValue(id, record, detail: true), style: PaText.heroTitle.copyWith(color: t.accent)),
        Text(
          _readingMeta(id, record, history: history),
          style: PaText.caption.copyWith(color: t.muted),
        ),
        for (final line in _extraValues(id, record)) Padding(padding: const EdgeInsets.only(top: 6), child: Text(line)),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('原始数据', style: PaText.button),
          children: [
            Builder(
              builder: (_) =>
                  SelectableText(_pretty(record), style: const TextStyle(fontFamily: 'monospace', fontSize: 13)),
            ),
          ],
        ),
      ],
    );
  }
}
