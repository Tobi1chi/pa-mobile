// The few host settings the phone may change, and the commands that change them.

import 'dart:convert';

/// Where the last known values are kept on the phone.
const hostSettingsKey = 'host.settings';

class HostModel {
  const HostModel(this.id, this.name, this.provider);

  /// `provider/model`, as the host stores it.
  final String id;
  final String name;
  final String provider;
}

class HostSettings {
  const HostSettings({
    required this.model,
    required this.models,
    required this.quietDaily,
    required this.quietStart,
    required this.quietEnd,
    required this.quietUntil,
    required this.dailyNotifyCap,
  });

  static HostSettings? parse(String? raw) {
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final model = data['model'] as Map<String, dynamic>;
      final quiet = data['quiet'] as Map<String, dynamic>;
      return HostSettings(
        model: model['current'] as String?,
        models: [
          for (final m in (model['options'] as List).cast<Map<String, dynamic>>())
            HostModel(m['id'] as String, m['name'] as String, m['provider'] as String),
        ],
        quietDaily: quiet['enabled'] as bool,
        quietStart: quiet['start'] as String,
        quietEnd: quiet['end'] as String,
        quietUntil: DateTime.tryParse(quiet['until'] as String? ?? ''),
        dailyNotifyCap: (data['dailyNotifyCap'] as num).toInt(),
      );
    } on Object {
      return null;
    }
  }

  final String? model;
  final List<HostModel> models;
  final bool quietDaily;
  final String quietStart;
  final String quietEnd;
  final DateTime? quietUntil;

  /// 0 means no limit.
  final int dailyNotifyCap;

  String get modelName => models.where((m) => m.id == model).firstOrNull?.name ?? model?.split('/').last ?? '未知';
  String get quietWindow => '$quietStart–$quietEnd';
  bool quietNow(DateTime now) => quietUntil?.isAfter(now) ?? false;

  String quietLabel(DateTime now) => quietNow(now)
      ? '安静到 ${clockTime(quietUntil!)}'
      : quietDaily
          ? quietWindow
          : '关';

  String get notifyLabel => dailyNotifyCap == 0
      ? '不限'
      : notifyLevels.where((l) => l.cap == dailyNotifyCap).firstOrNull?.label ?? '每天 $dailyNotifyCap 次';
}

String clockTime(DateTime at) {
  final t = at.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}';
}

const notifyLevels = [
  (arg: 'low', label: '少', cap: 2),
  (arg: 'mid', label: '适中', cap: 5),
  (arg: 'high', label: '多', cap: 10),
];

enum QuickCommand {
  /// Acts at once, the others offer choices.
  stop('停下她正在做的事'),
  model('换模型'),
  quiet('勿扰'),
  proactive('主动找你的频率');

  const QuickCommand(this.title);
  final String title;
}

/// What the host reports after it was asked to stop her.
String stopSummary(Map<String, dynamic> result) {
  final workers = (result['workers'] as num?)?.toInt() ?? 0;
  final background = (result['background'] as num?)?.toInt() ?? 0;
  final left = background > 0 ? '，还有 $background 个后台命令在跑' : '';
  if (result['stopped'] != true) return '她现在没在忙$left';
  if (result['settled'] != true) return '已叫停，手头这一步还在收尾$left';
  return '停下了${workers > 0 ? '，派出去的 $workers 件也停了' : ''}$left';
}

/// One choice below a command. [change] is what the host is asked to store.
class QuickOption {
  const QuickOption({
    required this.arg,
    required this.title,
    required this.change,
    required this.done,
    this.detail,
    this.selected = false,
  });
  final String arg;
  final String title;
  final String? detail;
  final bool selected;
  final Map<String, Object?> change;

  /// Told once the host has confirmed.
  final String done;
}

/// What stands in the composer, read as a command.
class QuickInput {
  const QuickInput(this.name, this.arg);

  /// Lower case, possibly unfinished or misspelt.
  final String name;

  /// Null until a space follows the name.
  final String? arg;

  // Chinese keyboards type 、 or ／ on the / key, and keyboards add spaces of
  // their own. Those around a message are dropped when it is sent, so here too.
  static final _shape = RegExp(r'^\s*[/／、]([A-Za-z]*)(?:[ \u3000]+([^\n]*))?\s*$');

  /// Null when the text is a message for her, such as `/home/x 里有什么`.
  static QuickInput? parse(String text) {
    final m = _shape.firstMatch(text);
    if (m == null) return null;
    final input = QuickInput(m[1]!.toLowerCase(), m[2]?.trim());
    if (input.arg == null) return input;
    // `/tmp 里有什么` is about a folder, `/modle flash` is a slip.
    return input.command != null || input.suggestion != null ? input : null;
  }

  QuickCommand? get command => QuickCommand.values.where((c) => c.name == name).firstOrNull;

  /// Commands to list while the name is still being typed.
  List<QuickCommand> get matches => [for (final c in QuickCommand.values) if (c.name.startsWith(name)) c];

  /// The command that was probably meant.
  QuickCommand? get suggestion {
    if (name.length < 3) return null;
    if (matches.length == 1) return matches.first;
    // Short names are close to anything: /tmp is not a slip for /stop.
    final slips = name.length < 5 ? 1 : 2;
    return QuickCommand.values.where((c) => c.name[0] == name[0] && _distance(name, c.name) <= slips).firstOrNull;
  }
}

int _distance(String a, String b) {
  var row = List.generate(b.length + 1, (i) => i);
  for (var i = 0; i < a.length; i++) {
    final next = [i + 1];
    for (var j = 0; j < b.length; j++) {
      final swap = row[j] + (a[i] == b[j] ? 0 : 1);
      final edge = (row[j + 1] < next[j] ? row[j + 1] : next[j]) + 1;
      next.add(swap < edge ? swap : edge);
    }
    row = next;
  }
  return row.last;
}

String _span(int minutes) => minutes % 60 == 0 ? '${minutes ~/ 60} 小时' : '$minutes 分钟';

QuickOption _pause(int minutes, DateTime now, {String? arg}) => QuickOption(
      arg: arg ?? (minutes % 60 == 0 ? '${minutes ~/ 60}h' : '${minutes}m'),
      title: '安静 ${_span(minutes)}',
      detail: '到 ${clockTime(now.add(Duration(minutes: minutes)))}',
      change: {'quietMinutes': minutes},
      done: '安静到 ${clockTime(now.add(Duration(minutes: minutes)))}，急事仍会找你',
    );

List<QuickOption> quickOptions(QuickCommand command, HostSettings s, DateTime now) => switch (command) {
      QuickCommand.stop => const [],
      QuickCommand.model => [
          for (final m in s.models)
            QuickOption(
              arg: m.id,
              title: m.name,
              detail: m.provider,
              selected: m.id == s.model,
              change: {'model': m.id},
              done: '已换成 ${m.name}',
            ),
        ],
      QuickCommand.quiet => [
          if (s.quietNow(now))
            QuickOption(
              arg: 'off',
              title: '现在结束安静',
              detail: s.quietDaily ? '每天 ${s.quietWindow} 照旧' : '原定到 ${clockTime(s.quietUntil!)}',
              change: const {'quietMinutes': 0},
              done: '安静已结束',
            ),
          for (final h in const [1, 3, 8]) _pause(h * 60, now),
          s.quietDaily
              ? QuickOption(
                  arg: s.quietNow(now) ? '' : 'off',
                  title: '关掉每天的勿扰',
                  detail: '现在是每天 ${s.quietWindow}',
                  change: const {'quietDaily': false},
                  done: '每天的勿扰已关',
                )
              : QuickOption(
                  arg: 'on',
                  title: '每天 ${s.quietWindow}',
                  detail: '时段在电脑上改',
                  change: const {'quietDaily': true},
                  done: '每天 ${s.quietWindow} 勿扰，急事仍会找你',
                ),
        ],
      QuickCommand.proactive => [
          for (final l in notifyLevels)
            QuickOption(
              arg: l.arg,
              title: l.label,
              detail: '每天最多 ${l.cap} 次',
              selected: l.cap == s.dailyNotifyCap,
              change: {'dailyNotifyCap': l.cap},
              done: '主动找你：${l.label}，每天最多 ${l.cap} 次',
            ),
        ],
    };

/// The options that fit what was typed after the command.
List<QuickOption> matchOptions(QuickCommand command, HostSettings s, DateTime now, String arg) {
  final all = quickOptions(command, s, now);
  final q = arg.toLowerCase();
  if (q.isEmpty) return all;
  final exact = [for (final o in all) if (o.arg.toLowerCase() == q || o.title.toLowerCase() == q) o];
  if (exact.isNotEmpty) return exact;
  if (command == QuickCommand.quiet) {
    final m = RegExp(r'^(\d+(?:\.\d+)?)(m|min|h)$').firstMatch(q);
    if (m == null) return [for (final o in all) if (o.arg.startsWith(q)) o];
    final minutes = (double.parse(m[1]!) * (m[2] == 'h' ? 60 : 1)).round();
    return minutes > 0 && minutes <= 24 * 60 ? [_pause(minutes, now, arg: q)] : const [];
  }
  return [for (final o in all) if (o.arg.toLowerCase().contains(q) || o.title.toLowerCase().contains(q)) o];
}

String noMatch(QuickCommand command, String arg) => switch (command) {
      QuickCommand.stop => '/stop 后面不用写别的',
      QuickCommand.quiet when arg.toLowerCase() == 'off' => '现在没有开勿扰',
      QuickCommand.quiet when arg.toLowerCase() == 'on' => '每天的勿扰已经开着',
      QuickCommand.model => '没有对得上的模型',
      QuickCommand.quiet => '可以写 1h、30m、on、off，最长 24h',
      QuickCommand.proactive => '可以写 low、mid、high',
    };
