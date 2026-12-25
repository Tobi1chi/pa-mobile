// 看板 / 事件 / 她做了什么 (NewBoard, NewWebBoard, NewEvents, NewLog).
// All three read the host's mobile dashboard snapshot; the cached copy shows
// first and the live one replaces it when it arrives.

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../store/thread_store.dart';
import 'app.dart';
import 'approval_sheet.dart';
import 'pa_selectors.dart';
import 'theme.dart';
import 'widgets/common.dart';

enum DashboardPage { board, events, activity }

typedef _Json = Map<String, dynamic>;

List<_Json> _rows(Object? v) => (v as List?)?.whereType<_Json>().toList() ?? const [];

DateTime? _at(Object? raw) => switch (raw) {
      int millis => DateTime.fromMillisecondsSinceEpoch(millis),
      String iso => DateTime.tryParse(iso)?.toLocal(),
      _ => null,
    };

bool _sameDay(DateTime? a, DateTime b) => a != null && a.year == b.year && a.month == b.month && a.day == b.day;

String _hm(DateTime? t) =>
    t == null ? '' : '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Short time for list rows: "16:20" today, "昨天 16:20", else "12月3日".
String _when(DateTime? t, DateTime now) {
  if (t == null) return '';
  if (_sameDay(t, now)) return _hm(t);
  if (_sameDay(t, now.subtract(const Duration(days: 1)))) return '昨天 ${_hm(t)}';
  return '${t.month}月${t.day}日';
}

List<_Json> _rayneo(String? raw) {
  if (raw == null) return const [];
  try {
    return _rows(jsonDecode(raw));
  } on FormatException {
    return const [];
  }
}

/// Numbers shown on the menu tiles and page subtitles.
class DashSummary {
  const DashSummary({
    this.following = 0,
    this.waiting = 0,
    this.doneWeek = 0,
    this.activityToday = 0,
    this.eventsToday = 0,
  });

  final int following;
  final int waiting;
  final int doneWeek;
  final int activityToday;
  final int eventsToday;

  factory DashSummary.of(Map<String, dynamic>? data, String? rayneoActivity, [DateTime? now]) {
    final today = now ?? DateTime.now();
    final cards = _rows(data?['cards']);
    final open = cards.where((c) => c['closedAt'] == null);
    var events = 0;
    for (final s in _rows(data?['sources'])) {
      events += _rows(s['recent']).where((e) => _sameDay(_at(e['at']), today)).length;
    }
    return DashSummary(
      following: open.length,
      waiting: open.where((c) => (c['waiting'] as String? ?? '').isNotEmpty).length,
      doneWeek: cards.length - open.length,
      activityToday: [..._rows(data?['activity']), ..._rayneo(rayneoActivity)]
          .where((a) => _sameDay(_at(a['at']), today))
          .length,
      eventsToday: events,
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen(this.page, {super.key});

  final DashboardPage page;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late final _controller = PaScope.read(context);
  _Json? _data;
  bool _loading = false;
  bool _failed = false;
  String _filter = '';

  @override
  void initState() {
    super.initState();
    _data = _controller.cachedMobileDashboard;
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final data = await _controller.loadMobileDashboard();
      if (mounted) setState(() => (_data = data, _failed = false));
    } on Exception {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PaSelector<(int, String?)>(
      selector: (c) => (c.store.revision, c.store.meta('rayneo.activity')),
      builder: (context, v, _) {
        final now = DateTime.now();
        final summary = DashSummary.of(_data, v.$2, now);
        final (title, subtitle, body) = switch (widget.page) {
          DashboardPage.board => ('看板', _boardSubtitle(summary), _board(summary)),
          DashboardPage.events => ('事件', '今天进来 ${summary.eventsToday} 件', _events(now)),
          DashboardPage.activity => ('她做了什么', '这些没打扰你', _activity(now, v.$2)),
        };
        return PaSubPage(
          page: 'dashboard',
          title: title,
          subtitle: subtitle,
          trailing: _loading
              ? const SizedBox(width: 44, height: 44, child: Center(child: _Spinner()))
              : RoundButton(icon: PaIcons.sync, label: '刷新', onTap: _refresh),
          children: [
            if (_failed || (_data == null && !_loading)) _StaleNote(at: _at(_data?['at']), none: _data == null),
            ...body,
          ],
        );
      },
    );
  }

  String _boardSubtitle(DashSummary s) {
    final waiting = s.waiting + _controller.pendingApprovals.length + (_browserWaits ? 1 : 0);
    if (_data == null) return _loading ? '正在同步…' : '本机 $waiting 件等你';
    return waiting == 0 ? '${s.following} 件在跟' : '${s.following} 件在跟，$waiting 件等你';
  }

  bool get _browserWaits {
    final browser = _data?['browser'] as _Json?;
    return browser?['running'] == true && (browser?['waiting'] == true || browser?['takenOver'] == true);
  }

  // ---- 看板 ----

  List<Widget> _board(DashSummary s) {
    final cards = _rows(_data?['cards']);
    final approvals = _controller.pendingApprovals;
    if (_data == null) {
      return [for (final a in approvals) _ApprovalCard(a)];
    }
    final browser = _data?['browser'] as _Json?;
    final open = cards.where((c) => c['closedAt'] == null).toList()
      ..sort((a, b) => (_waits(b) ? 1 : 0) - (_waits(a) ? 1 : 0));
    final waiting = open.where(_waits).toList();
    final done = cards.where((c) => c['closedAt'] != null).toList();
    final tabs = [
      ('', '在跟 ${open.length}'),
      ('waiting', '等你 ${waiting.length + approvals.length + (_browserWaits ? 1 : 0)}'),
      ('done', '本周做完 ${done.length}'),
    ];
    final browserCard = browser != null && browser['running'] == true ? _BrowserCard(browser) : null;
    final shown = switch (_filter) {
      'waiting' => waiting,
      'done' => done,
      _ => open,
    };
    final list = <Widget>[
      if (browserCard != null && (_filter == '' || (_filter == 'waiting' && _browserWaits))) browserCard,
      if (_filter == 'waiting') for (final a in approvals) _ApprovalCard(a),
      for (final c in shown) _BoardCard(c, onTap: () => _showCard(c)),
    ];
    return [
      _FilterPills(tabs: tabs, selected: _filter, onSelect: (k) => setState(() => _filter = k)),
      if (list.isEmpty) _EmptyNote(_loading ? '正在同步…' : switch (_filter) {
        'waiting' => '没有等你的事',
        'done' => '这周还没有做完的',
        _ => '她手上没有在跟的事',
      }),
      ...list,
    ];
  }

  static bool _waits(_Json c) => (c['waiting'] as String? ?? '').isNotEmpty;

  void _showCard(_Json card) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) {
        final t = PaTokens.of(context);
        final fields = [
          ('现在', card['status']),
          ('下一步', card['next']),
          ('等你', card['waiting']),
        ].where((f) => (f.$2 as String? ?? '').isNotEmpty);
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SheetHandle(),
              const SizedBox(height: 8),
              Text(card['goal'] as String? ?? '', style: PaText.callTitle.copyWith(color: t.ink)),
              const SizedBox(height: 14),
              PaCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (label, value) in fields) ...[
                      Text(label, style: PaText.label.copyWith(color: t.muted, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(value as String, style: PaText.body.copyWith(color: t.ink)),
                      const SizedBox(height: 10),
                    ],
                    Text('更新于 ${_when(_at(card['updatedAt']), DateTime.now())}',
                        style: PaText.label.copyWith(color: t.muted)),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ---- 事件 ----

  List<Widget> _events(DateTime now) {
    final sources = _rows(_data?['sources']);
    final tabs = [
      ('', '全部'),
      for (final s in sources)
        if (_rows(s['recent']).isNotEmpty) (s['id'] as String? ?? '', '${s['label']} ${_rows(s['recent']).length}'),
    ];
    final rows = <(DateTime?, _Json, _Json)>[
      for (final s in sources)
        if (_filter == '' || s['id'] == _filter)
          for (final e in _rows(s['recent'])) (_at(e['at']), e, s),
    ]..sort((a, b) => (b.$1 ?? DateTime(0)).compareTo(a.$1 ?? DateTime(0)));
    final errors = [for (final s in sources) if (s['recentError'] != null) s['label'] as String? ?? ''];
    return [
      if (sources.isNotEmpty) _FilterPills(tabs: tabs, selected: _filter, onSelect: (k) => setState(() => _filter = k)),
      if (rows.isEmpty)
        _EmptyNote(_loading ? '正在同步…' : '最近没有新事件')
      else
        PaCard(
          padding: EdgeInsets.zero,
          child: Column(children: [
            for (var i = 0; i < rows.length; i++)
              _EventRow(
                event: rows[i].$2,
                source: rows[i].$3,
                time: _when(rows[i].$1, now),
                last: i == rows.length - 1,
              ),
          ]),
        ),
      if (errors.isNotEmpty) _EmptyNote('${errors.join('、')}暂时读不到'),
    ];
  }

  // ---- 她做了什么 ----

  List<Widget> _activity(DateTime now, String? rayneoRaw) {
    final cards = _rows(_data?['cards']);
    final rows = [
      for (final a in _rows(_data?['activity'])) (_at(a['at']), a['title'] as String? ?? '', a['source'] as String? ?? '', a['cardId']),
      for (final r in _rayneo(rayneoRaw)) (_at(r['at']), r['title'] as String? ?? '', 'rayneo', null),
    ]..sort((a, b) => (b.$1 ?? DateTime(0)).compareTo(a.$1 ?? DateTime(0)));
    final today = rows.where((r) => _sameDay(r.$1, now)).toList();
    final bySource = <String, int>{};
    for (final r in today) {
      bySource.update(_sourceLabel(r.$3), (n) => n + 1, ifAbsent: () => 1);
    }
    final top = (bySource.entries.toList()..sort((a, b) => b.value - a.value)).take(3).toList();
    final rest = today.length - top.fold<int>(0, (n, e) => n + e.value);
    return [
      if (today.isNotEmpty)
        _TodayCard(total: today.length, parts: [
          for (final e in top) (e.value, e.key),
          if (rest > 0) (rest, '其他'),
        ]),
      if (rows.isEmpty) _EmptyNote(_loading ? '正在同步…' : '这周她还没替你做什么'),
      for (final r in rows)
        _LogRow(
          time: _when(r.$1, now),
          title: r.$2,
          source: _sourceLabel(r.$3),
          kind: r.$3,
          onTap: r.$4 == null
              ? null
              : () {
                  final card = cards.where((c) => c['id'] == r.$4).firstOrNull;
                  if (card != null) _showCard(card);
                },
        ),
    ];
  }
}

String _sourceLabel(String source) {
  final s = source.toLowerCase();
  if (s.contains('mail') || s.contains('邮件')) return '邮件';
  if (s.contains('calendar') || s.contains('日历') || s.contains('日程')) return '日程';
  if (s.contains('phone') || s.contains('call') || s.contains('电话')) return '电话';
  if (s.contains('feishu') || s.contains('lark') || s.contains('飞书')) return '飞书';
  if (s.contains('rayneo') || s.contains('glass')) return '眼镜';
  if (s.contains('memory') || s.contains('dream') || s.contains('记忆')) return '记忆';
  if (s.contains('browser') || s.contains('浏览器')) return '浏览器';
  return source.isEmpty ? '其他' : source;
}

/// Icon and its tinted disc for a source / event kind.
(PaIconData, Color, Color) _sourceIcon(String hint) {
  final s = hint.toLowerCase();
  if (s.contains('mail') || s.contains('邮件')) return (PaIcons.mail, const Color(0xFF1A5FD0), const Color(0xFFE8F0FE));
  if (s.contains('train') || s.contains('12306') || s.contains('flight') || s.contains('航班')) {
    return (PaIcons.train, const Color(0xFFB4302A), const Color(0xFFFDECEC));
  }
  if (s.contains('phone') || s.contains('call') || s.contains('电话')) {
    return (PaIcons.phone, const Color(0xFFB4302A), const Color(0xFFFDECEC));
  }
  if (s.contains('calendar') || s.contains('日历') || s.contains('日程') || s.contains('feishu') || s.contains('飞书')) {
    return (PaIcons.calendar, Disc.green.$1, Disc.green.$2);
  }
  if (s.contains('memory') || s.contains('dream') || s.contains('记忆')) return (PaIcons.moon, Disc.purple.$1, Disc.purple.$2);
  if (s.contains('rayneo') || s.contains('眼镜')) return (PaIcons.glasses, Disc.grey.$1, Disc.grey.$2);
  if (s.contains('browser') || s.contains('浏览器')) return (PaIcons.monitor, Disc.indigo.$1, Disc.indigo.$2);
  return (PaIcons.bell, Disc.indigo.$1, Disc.indigo.$2);
}

class _Spinner extends StatelessWidget {
  const _Spinner();
  @override
  Widget build(BuildContext context) => SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2, color: PaTokens.of(context).muted),
      );
}

class _StaleNote extends StatelessWidget {
  const _StaleNote({required this.at, required this.none});
  final DateTime? at;
  final bool none;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Text(
          none ? '暂时读不到电脑上的数据' : '电脑暂时连不上 · 显示 ${_when(at, DateTime.now())} 的记录',
          style: PaText.caption.copyWith(color: PaTokens.of(context).muted),
        ),
      );
}

class _EmptyNote extends StatelessWidget {
  const _EmptyNote(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text(text, style: PaText.caption.copyWith(color: PaTokens.of(context).muted))),
      );
}

class _FilterPills extends StatelessWidget {
  const _FilterPills({required this.tabs, required this.selected, required this.onSelect});
  final List<(String, String)> tabs;
  final String selected;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      child: Row(children: [
        for (final (key, label) in tabs)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Pressable(
              onTap: () => onSelect(key),
              largeTarget: true,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                height: 34,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: key == selected ? t.ink : t.card,
                  borderRadius: BorderRadius.circular(17),
                ),
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: key == selected ? FontWeight.w600 : FontWeight.w400,
                    color: key == selected ? t.onInk : t.text2,
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.fg, this.bg);
  final String text;
  final Color fg;
  final Color bg;
  @override
  Widget build(BuildContext context) => Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(11)),
        child: Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
      );
}

const _waitBorder = Color(0xFFF6E3C6);

class _CardShell extends StatelessWidget {
  const _CardShell({required this.children, this.waiting = false, this.onTap, this.gap = 12});
  final List<Widget> children;
  final bool waiting;
  final VoidCallback? onTap;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final box = Container(
      padding: const EdgeInsets.all(16),
      decoration: paSurface(
        t, waiting ? null : 'card',
        color: t.card,
        radius: Pa.r22,
        border: waiting ? Border.all(color: t.isDark ? const Color(0x55F2A43A) : _waitBorder) : null,
        shadow: waiting && !t.isDark
            ? const [
                BoxShadow(color: Color(0x0A141428), blurRadius: 2, offset: Offset(0, 1)),
                BoxShadow(color: Color(0x1FC27814), blurRadius: 28, offset: Offset(0, 12)),
              ]
            : t.cardShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (var i = 0; i < children.length; i++) ...[if (i > 0) SizedBox(height: gap), children[i]],
      ]),
    );
    return onTap == null ? box : Pressable(onTap: onTap, child: box);
  }
}

class _CardHead extends StatelessWidget {
  const _CardHead(this.title, this.tag);
  final String title;
  final Widget? tag;
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: Text(title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: PaTokens.of(context).ink)),
        ),
        if (tag != null) ...[const SizedBox(width: 8), tag!],
      ]);
}

class _BoardCard extends StatelessWidget {
  const _BoardCard(this.card, {this.onTap});
  final _Json card;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final waiting = card['waiting'] as String? ?? '';
    final closed = card['closedAt'] != null;
    final line = [waiting, card['next'], card['status']]
        .whereType<String>()
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');
    final tag = closed
        ? _Tag('做完了', Tier.digest.fg, Tier.digest.bg)
        : waiting.isNotEmpty
            ? _Tag('等你', Tier.remind.fg, Tier.remind.bg)
            : _Tag('她在办', Tier.notify.fg, Tier.notify.bg);
    return _CardShell(
      waiting: waiting.isNotEmpty && !closed,
      gap: 8,
      onTap: onTap,
      children: [
        _CardHead(card['goal'] as String? ?? '', tag),
        if (line.isNotEmpty)
          Text(line, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, height: 20 / 14, color: t.text2)),
      ],
    );
  }
}

class _ApprovalCard extends StatelessWidget {
  const _ApprovalCard(this.item);
  final ThreadItem item;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final a = item.approval;
    final summary = ParsedApproval(a.body, title: a.title).summary ?? '';
    return _CardShell(
      waiting: true,
      gap: 8,
      onTap: () => showApprovalSheet(context, item.id),
      children: [
        _CardHead(a.title, _Tag(switch (waitShort(a)) { final w? => '等你 · $w', _ => '等你' }, Tier.remind.fg, Tier.remind.bg)),
        if (summary.isNotEmpty)
          Text(summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, height: 20 / 14, color: t.text2)),
      ],
    );
  }
}

/// Browser task (NewWebBoard). The host doesn't stream thumbnails yet, so the
/// 112×70 frame shows the page title instead of a live picture.
class _BrowserCard extends StatelessWidget {
  const _BrowserCard(this.state);
  final _Json state;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final waits = state['waiting'] == true;
    final mine = state['takenOver'] == true;
    final paused = state['paused'] == true;
    final title = state['title'] as String? ?? '浏览器';
    final step = state['step'];
    final (tag, line) = mine
        ? (_Tag('你在操作', Tier.remind.fg, Tier.remind.bg), '画面交给你了，弄好了交还给她')
        : waits
            ? (_Tag('等你', Tier.remind.fg, Tier.remind.bg), '她卡住了，要你来一下')
            : paused
                ? (_Tag('已暂停', t.text2, t.fill), '暂停了，等你说继续')
                : (_Tag('她在办', Tier.notify.fg, Tier.notify.bg), step is int ? '在做第 $step 步' : '她在浏览器里操作');
    return _CardShell(
      waiting: waits || mine,
      onTap: () => PaScope.openBrowserTakeover(context),
      children: [
        _CardHead(title, tag),
        Row(children: [
          Container(
            width: 112,
            height: 70,
            decoration: BoxDecoration(
              color: const Color(0xFF1C1B26),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color: waits || mine ? const Color(0xFFF2A43A) : t.hairline,
                  spreadRadius: waits || mine ? 2 : 1,
                ),
              ],
            ),
            padding: const EdgeInsets.all(8),
            child: Stack(children: [
              Center(child: PaIcon(PaIcons.monitor, size: 22, color: const Color(0x99FFFFFF))),
              if (!waits && !mine && !paused)
                Positioned(
                  left: -2,
                  bottom: -2,
                  child: Container(
                    height: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(color: const Color(0xB315161E), borderRadius: BorderRadius.circular(9)),
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      _Dot(color: Color(0xFF8F8AFF), size: 6),
                      SizedBox(width: 4),
                      Text('实时', style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Colors.white)),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(width: 12),
          Expanded(child: Text(line, style: TextStyle(fontSize: 14, height: 20 / 14, color: t.text2))),
        ]),
        if (waits)
          Align(
            alignment: Alignment.centerLeft,
            child: PaButton(
              '我来',
              kind: BtnKind.primary,
              icon: PaIcons.hand,
              height: 36,
              fontSize: 14,
              shadow: true,
              onTap: () => PaScope.openBrowserTakeover(context),
            ),
          ),
      ],
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color, this.size = 7});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) =>
      Container(width: size, height: size, decoration: BoxDecoration(color: color, shape: BoxShape.circle));
}

class _EventRow extends StatelessWidget {
  const _EventRow({required this.event, required this.source, required this.time, required this.last});
  final _Json event;
  final _Json source;
  final String time;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final label = source['label'] as String? ?? '';
    final (icon, fg, bg) = _sourceIcon('${event['kind'] ?? ''} ${source['id'] ?? ''} $label');
    final level = event['tier'] is int ? Tier.of(event['tier'] as int) : null;
    final handling = event['handling'] as String?;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: t.divider))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconDisc(icon, fg: fg, bg: bg),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(event['title'] as String? ?? '',
                maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, height: 21 / 15, color: t.ink)),
            const SizedBox(height: 3),
            Text(time.isEmpty ? label : '$time · $label', style: TextStyle(fontSize: 12, color: t.muted)),
          ]),
        ),
        if (level != null) ...[
          const SizedBox(width: 8),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _Tag('${level.level} 档 · ${handling ?? level.label}', level.fg, level.bg),
          ),
        ],
      ]),
    );
  }
}

class _TodayCard extends StatelessWidget {
  const _TodayCard({required this.total, required this.parts});
  final int total;
  final List<(int, String)> parts;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        borderRadius: Pa.r22,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF3E4BD0), Color(0xFF6A5CF0)],
        ),
        boxShadow: [BoxShadow(color: Color(0x474655D4), blurRadius: 30, offset: Offset(0, 14))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('今天 · $total 件', style: const TextStyle(fontSize: 13, color: Color(0xCCFFFFFF))),
        const SizedBox(height: 12),
        Row(children: [
          for (final (n, label) in parts)
            Expanded(
              child: Column(children: [
                Text('$n', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white)),
                const SizedBox(height: 2),
                Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: Color(0xCCFFFFFF))),
              ]),
            ),
        ]),
      ]),
    );
  }
}

class _LogRow extends StatelessWidget {
  const _LogRow({required this.time, required this.title, required this.source, required this.kind, this.onTap});
  final String time;
  final String title;
  final String source;
  final String kind;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final (icon, fg, bg) = _sourceIcon('$kind $title');
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
          width: 52,
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(time, maxLines: 1, style: TextStyle(fontSize: 13, color: t.muted)),
          ),
        ),
        IconDisc(icon, fg: fg, bg: bg, size: 32),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 15, height: 22 / 15, color: t.ink)),
            const SizedBox(height: 2),
            Text(source, style: TextStyle(fontSize: 12, color: t.muted)),
          ]),
        ),
        if (onTap != null) PaIcon(PaIcons.chevronRight, size: 16, color: t.placeholder),
      ]),
    );
    return onTap == null ? row : Pressable(onTap: onTap, child: row);
  }
}
