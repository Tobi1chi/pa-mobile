import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../net/host_api.dart';
import '../util/uuid.dart';
import 'app.dart';
import 'device_signals_screen.dart';
import 'format.dart';
import 'theme.dart';
import 'widgets/common.dart';

String _address(String action, [Map<String, String> fields = const {}]) => Uri(
  path: '/pa-app/mobile/memory',
  queryParameters: {'action': action, ...fields},
).toString();

class MemoryScreen extends StatefulWidget {
  const MemoryScreen({super.key});

  @override
  State<MemoryScreen> createState() => _MemoryScreenState();
}

class _MemoryScreenState extends State<MemoryScreen> {
  late final _controller = PaScope.read(context);
  final _search = TextEditingController();
  List<Map<String, dynamic>> _items = [];
  Map<String, dynamic>? _summary;
  String? _category;
  int? _next;
  bool _busy = false;
  bool _offline = false;
  DateTime? _syncedAt;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _refresh({bool more = false}) async {
    if (_busy) return;
    final path = _address('list', {
      'category': ?_category,
      if (_search.text.trim().isNotEmpty) 'query': _search.text.trim(),
      if (more) 'offset': '${_next ?? 0}',
    });
    final cacheKey = 'memory:$path';
    setState(() => _busy = true);
    Map<String, dynamic>? page;
    var summary = _summary;
    var offline = false;
    try {
      if (!more) {
        summary = await _controller.mobileData(
          _address('summary'),
          cacheKey: 'memory.summary',
        );
      }
      page = await _controller.mobileData(path, cacheKey: cacheKey);
    } on Exception {
      offline = true;
      summary ??= _controller.cachedMobileData('memory.summary');
      page = _controller.cachedMobileData(cacheKey);
    } finally {
      if (mounted) {
        setState(() {
          _summary = summary;
          final rows = (page?['items'] as List? ?? const [])
              .cast<Map<String, dynamic>>();
          _items = more ? [..._items, ...rows] : rows;
          _next = page?['next'] as int?;
          _offline = offline;
          if (!offline) _syncedAt = DateTime.now();
          _busy = false;
        });
      }
    }
  }

  Future<void> _detail(Map<String, dynamic> item) async {
    final id = item['id'] as String;
    final key = 'memory.detail:$id';
    var data = _controller.cachedMobileData(key) ?? item;
    try {
      data = await _controller.mobileData(
        _address('detail', {'id': id}),
        cacheKey: key,
      );
    } on Exception {
      // Present the most recent snapshot available for this entry.
    }
    if (!mounted) return;
    final edit = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(data['category'] as String),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(data['text'] as String),
              const SizedBox(height: 12),
              for (final evidence
                  in (data['evidence'] as List? ?? const []).cast<Map>())
                ListTile(
                  title: Text('${evidence['quote'] ?? ''}'),
                  subtitle: Text(_evidenceLabel(evidence)),
                ),
              if (data['provenance'] case {'source': String source})
                Text('来源 · $source'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          if (_controller.isOnline && data['invalidAt'] == null)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('修改'),
            ),
        ],
      ),
    );
    if (edit != true || !mounted) return;
    var changed = data['text'] as String;
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('修改记忆'),
        content: TextFormField(
          initialValue: changed,
          minLines: 2,
          maxLines: 6,
          onChanged: (value) => changed = value,
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (save != true || changed.trim().isEmpty || !mounted) return;
    await _mutate('edit', {
      'id': id,
      'version': data['version'],
      'text': changed,
      'requestId': uuidV4(),
    });
  }

  Future<void> _mutate(String action, Map<String, Object?> values) async {
    try {
      await _controller.mobileData(_address(action), values: values);
      await _refresh();
    } on HostApiException catch (error) {
      _message(error.status == 409 ? '主机已有更新，请刷新后再试' : '主机未保存此操作');
    } on Exception {
      _message('无法连接主机');
    }
  }

  Future<void> _undo(Map batch) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('撤回 ${batch['date']} 的整理？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('撤回'),
          ),
        ],
      ),
    );
    if (confirm == true && mounted) await _mutate('undo', {'id': batch['id']});
  }

  Future<void> _showBatches(List<Map> batches) async {
    final batch = await showModalBottomSheet<Map>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        final t = PaTokens.of(context);
        return Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .7),
          decoration: BoxDecoration(
            color: t.isDark ? t.bg : const Color(0xFFF7F7FA),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const SheetHandle(),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 14),
                child: Text('每晚整理', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: t.ink)),
              ),
              Flexible(
                child: SingleChildScrollView(
                  child: RowGroup(children: [
                    for (final batch in batches)
                      PaRow(
                        title: '${batch['date']}',
                        subtitle: _batchCounts(batch),
                        minHeight: 56,
                        chevron: false,
                        trailing: batch['undoneAt'] != null
                            ? Text('已撤回', style: TextStyle(fontSize: 14, color: t.muted))
                            : _offline
                                ? null
                                : PaButton('撤回', height: 32, fontSize: 13, onTap: () => Navigator.pop(context, batch)),
                      ),
                  ]),
                ),
              ),
            ]),
          ),
        );
      },
    );
    if (batch != null && mounted) await _undo(batch);
  }

  Future<void> _export() async {
    try {
      final bytes = await _controller.mobileRequest(_address('export'));
      if (!mounted) return;
      await FilePicker.saveFile(fileName: 'pa-memory.json', bytes: bytes);
    } on Exception {
      _message('暂时无法导出记忆');
    }
  }

  void _message(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _syncNow() async {
    if (_busy) return;
    await _refresh();
    if (mounted) unawaited(uploadPhoneSignals(_controller));
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final categories = (_summary?['categories'] as Map? ?? const {}).cast<String, Object?>();
    final batches = (_summary?['batches'] as List? ?? const []).cast<Map>();
    final count = _summary?['count'];
    final filtering = _category != null || _search.text.trim().isNotEmpty;
    return PaSubPage(
      title: '隐私与记忆',
      subtitle: count == null ? (_offline ? '暂时读不到电脑' : '正在读取…') : '她记住了 $count 件',
      trailing: _SyncPill(busy: _busy, offline: _offline, syncedAt: _syncedAt, onTap: _syncNow),
      children: [
        _SearchField(controller: _search, onSubmit: _refresh),
        if (categories.isNotEmpty) ...[
          const SectionLabel('记忆库'),
          PaCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final (i, e) in categories.entries.indexed)
                _CategoryChip(
                  label: e.key,
                  count: '${e.value}',
                  palette: _categoryPalette[e.key] ?? _categoryPalette.values.elementAt(i % _categoryPalette.length),
                  selected: _category == e.key,
                  onTap: _busy
                      ? null
                      : () {
                          setState(() => _category = _category == e.key ? null : e.key);
                          unawaited(_refresh());
                        },
                ),
            ]),
          ),
        ],
        if (filtering) ..._results(t),
        if (batches.isNotEmpty)
          RowGroup(children: [
            PaRow(
              title: _batchTitle(batches.first),
              disc: (PaIcons.sparkle, Disc.purple),
              value: _batchCounts(batches.first) ?? '${batches.first['date']}',
              minHeight: 56,
              onTap: _busy ? null : () => _showBatches(batches),
            ),
          ]),
        if (_controller.androidSync != null) ...[
          const SectionLabel('手机上采集'),
          const PhoneSignalsGrid(),
        ],
        RowGroup(children: [
          PaRow(title: '导出全部记忆', minHeight: 52, onTap: _offline ? null : _export),
        ]),
      ],
    );
  }

  List<Widget> _results(PaTokens t) {
    if (_busy && _items.isEmpty) {
      return [const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2)))];
    }
    if (_items.isEmpty) {
      return [
        Center(child: Text('没找到她记着的', style: TextStyle(fontSize: 14, color: t.muted))),
      ];
    }
    return [
      RowGroup(children: [
        for (final item in _items)
          PaRow(
            key: ValueKey(item['id']),
            title: item['text'] as String,
            subtitle: item['category'] as String?,
            minHeight: 56,
            onTap: () => _detail(item),
          ),
        if (_next != null)
          PaRow(
            title: '加载更多',
            titleStyle: TextStyle(fontSize: 15, color: t.accent),
            chevron: false,
            onTap: _busy ? null : () => _refresh(more: true),
          ),
      ]),
    ];
  }

  /// "昨晚整理" when the newest batch is from last night, else its date.
  static String _batchTitle(Map batch) {
    final d = DateTime.tryParse('${batch['date']}');
    if (d == null) return '最近整理';
    final today = DateUtils.dateOnly(DateTime.now());
    final diff = today.difference(DateUtils.dateOnly(d)).inDays;
    return switch (diff) { 0 => '今天整理', 1 => '昨晚整理', _ => '${d.month}月${d.day}日整理' };
  }

  /// Per-batch counts, when the host sends them.
  static String? _batchCounts(Map batch) {
    final added = batch['added'];
    final fixed = batch['corrected'];
    if (added is! num && fixed is! num) return null;
    return [if (added is num) '记住 $added', if (fixed is num) '改正 $fixed'].join(' · ');
  }
}

const _categoryPalette = <String, (Color, Color)>{
  '人': (Color(0xFF3E4BD0), Color(0xFFE8EAFF)),
  '偏好': (Color(0xFF9B3E6C), Color(0xFFFCE8F1)),
  '在跟的事': (Color(0xFF8A4B00), Color(0xFFFFE9CC)),
  '习惯': (Color(0xFF1B7A43), Color(0xFFE2F5E9)),
  '其他': (Color(0xFF4A4B5A), Color(0xFFF0F0F5)),
};

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.label,
    required this.count,
    required this.palette,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final String count;
  final (Color, Color) palette;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (fg, bg) = palette;
    return Semantics(
      button: true,
      selected: selected,
      child: Pressable(
        onTap: onTap,
        child: Container(
          height: 38,
          padding: const EdgeInsets.only(left: 14, right: 6),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(19),
            border: selected ? Border.all(color: fg, width: 1.5) : null,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: fg)),
            const SizedBox(width: 8),
            Container(
              constraints: const BoxConstraints(minWidth: 28),
              height: 26,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(13)),
              child: Center(
                widthFactor: 1,
                child: Text(count, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _SyncPill extends StatelessWidget {
  const _SyncPill({required this.busy, required this.offline, required this.syncedAt, required this.onTap});
  final bool busy;
  final bool offline;
  final DateTime? syncedAt;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final fg = offline ? t.muted : const Color(0xFF1B7A43);
    final label = busy
        ? '正在同步'
        : offline
            ? '上次同步'
            : syncedAt == null
                ? '同步'
                : '已同步 · ${_ago(syncedAt!)}';
    return Pressable(
      onTap: busy ? null : onTap,
      semanticLabel: '和远端同步',
      child: Container(
        height: 32,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(color: t.card.withValues(alpha: .75), borderRadius: BorderRadius.circular(16)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          PaIcon(PaIcons.sync, size: 14, color: fg),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: fg)),
        ]),
      ),
    );
  }

  static String _ago(DateTime at) {
    final m = DateTime.now().difference(at).inMinutes;
    if (m < 1) return '刚刚';
    if (m < 60) return '$m 分钟前';
    return '${m ~/ 60} 小时前';
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.controller, required this.onSubmit});
  final TextEditingController controller;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: 16, right: 4),
      decoration: BoxDecoration(color: t.card, borderRadius: BorderRadius.circular(22), boxShadow: t.cardShadow),
      child: Row(children: [
        PaIcon(PaIcons.search, size: 18, color: t.muted),
        const SizedBox(width: 10),
        Expanded(
          child: TextField(
            controller: controller,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => onSubmit(),
            style: TextStyle(fontSize: 15, color: t.ink),
            decoration: InputDecoration(
              isCollapsed: true,
              border: InputBorder.none,
              hintText: '搜她记住的事',
              hintStyle: TextStyle(fontSize: 15, color: t.placeholder),
            ),
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (_, v, _) => v.text.isEmpty
              ? const SizedBox(width: 12)
              : RoundButton(
                  icon: PaIcons.close,
                  label: '清空搜索',
                  size: 36,
                  iconSize: 14,
                  shadow: const [],
                  bg: Colors.transparent,
                  onTap: () {
                    controller.clear();
                    onSubmit();
                  },
                ),
        ),
      ]),
    );
  }
}

String _evidenceLabel(Map evidence) {
  final source = evidence['ref']?.toString() ?? '来源未知';
  final at = DateTime.tryParse(evidence['at']?.toString() ?? '')?.toLocal();
  return at == null ? source : '$source · ${dayTimeLabel(at, DateTime.now())}';
}
