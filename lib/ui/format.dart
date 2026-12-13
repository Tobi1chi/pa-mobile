String hm(DateTime t) => '${t.hour}:${t.minute.toString().padLeft(2, '0')}';

/// "今天 7:41", "昨天 23:10", "12月6日 9:00", "2025年3月1日 9:00".
String dayTimeLabel(DateTime t, DateTime now) {
  final d = DateTime(t.year, t.month, t.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(d).inDays;
  if (diff == 0) return '今天 ${hm(t)}';
  if (diff == 1) return '昨天 ${hm(t)}';
  if (t.year == now.year) return '${t.month}月${t.day}日 ${hm(t)}';
  return '${t.year}年${t.month}月${t.day}日 ${hm(t)}';
}

/// Time left until [expires]: "28 分钟", "2 小时", or null if passed.
String? remaining(DateTime expires, DateTime now) {
  final left = expires.difference(now);
  if (left.isNegative) return null;
  if (left.inMinutes < 1) return '不到 1 分钟';
  if (left.inMinutes < 60) return '${left.inMinutes} 分钟';
  if (left.inHours < 24) return '${left.inHours} 小时';
  return '${left.inDays} 天';
}

/// "12 分钟", "2 小时" for how long something has lasted.
String duration(Duration d) {
  if (d.inMinutes < 1) return '刚刚';
  if (d.inMinutes < 60) return '${d.inMinutes} 分钟';
  if (d.inHours < 24) return '${d.inHours} 小时';
  return '${d.inDays} 天';
}

/// Greeting for the big title: 早上好 / 中午好 / 下午好 / 晚上好.
String greeting(DateTime now) => switch (now.hour) {
      >= 5 && < 11 => '早上好',
      >= 11 && < 13 => '中午好',
      >= 13 && < 18 => '下午好',
      _ => '晚上好',
    };
