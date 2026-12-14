import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../protocol/frames.dart';
import '../store/thread_store.dart';
import 'app.dart';
import 'pa_selectors.dart';
import 'resource_pack.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/hero.dart';
import 'widgets/messages.dart';

/// The current selection belongs to the phone, independent of the paired host.
class MaterialPackRow extends StatelessWidget {
  const MaterialPackRow({super.key});

  @override
  Widget build(BuildContext context) => PaSelector<PackInfo?>(
    selector: (c) => c.packs.active,
    builder: (context, pack, _) => RowGroup(
      children: [
        PaRow(
          title: '材质包',
          subtitle: pack?.name ?? '默认',
          leading: _Cover(pack?.preview, size: 38),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const PackScreen())),
        ),
      ],
    ),
  );
}

class _Cover extends StatelessWidget {
  const _Cover(this.file, {this.size = 60});
  final File? file;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final fallback = ColoredBox(
      color: t.accentSoft,
      child: Center(
        child: PaIcon(PaIcons.palette, color: t.accent, size: size / 2),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * .26),
      child: SizedBox.square(
        dimension: size,
        child: file == null
            ? fallback
            : Image.file(
                file!,
                fit: BoxFit.cover,
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).ceil(),
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

void _notice(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text)));

class PackScreen extends StatefulWidget {
  const PackScreen({super.key});
  @override
  State<PackScreen> createState() => _PackScreenState();
}

class _PackScreenState extends State<PackScreen> {
  late final _packs = PaScope.read(context).packs;
  bool _busy = false;

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } on Exception catch (error) {
      if (mounted) _notice(context, error is FormatException ? error.message : '操作未完成，请检查文件和可用空间');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _import() async {
    final files = await FilePicker.pickFiles(type: FileType.custom, allowedExtensions: ['zip']);
    if (!mounted || files.isEmpty) return;
    final path = files.first.path;
    if (path == null) throw const FormatException('读不到文件，请先将 ZIP 保存到本机');
    await _preview(await _packs.importFile(File(path)));
  }

  Future<void> _preview(PackPreview pack) async {
    try {
      if (!mounted) return;
      final route = MaterialPageRoute<bool>(
        builder: (_) => _Preview(
          pack: pack,
          current: _packs.active?.uid == pack.info.uid,
          installed: _packs.installed.any((p) => p.uid == pack.info.uid),
        ),
      );
      final apply = await Navigator.of(context).push(route);
      // The preview can still paint file-backed images while the route exits.
      await route.completed;
      if (apply == true && mounted) {
        await _packs.apply(pack);
        if (mounted) _notice(context, '已应用「${pack.info.name}」');
      }
    } finally {
      await _packs.discard(pack);
    }
  }

  Future<void> _export(PackInfo pack) async {
    final bytes = await _packs.export(pack);
    if (!mounted) return;
    final filename = '${pack.id}-${pack.version}'.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final saved = await FilePicker.saveFile(fileName: '$filename.zip', bytes: bytes, mimeType: 'application/zip');
    if (mounted && saved != null) _notice(context, '已导出「${pack.name}」');
  }

  Future<void> _delete(PackInfo pack) async {
    final current = pack.uid == _packs.active?.uid;
    final remove = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个版本？'),
        content: Text('「${pack.name}」${pack.version}${current ? '\n删除后将恢复默认外观。' : ''}'),
        actions: [
          PaButton('取消', kind: BtnKind.text, onTap: () => Navigator.pop(ctx, false)),
          PaButton('删除', kind: BtnKind.text, fg: PaTokens.of(ctx).danger, onTap: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (remove == true && mounted) await _packs.delete(pack);
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final active = _packs.active;
    return PaSubPage(
      title: '材质包',
      trailing: PaButton(
        '导入 ZIP',
        kind: BtnKind.primary,
        icon: PaIcons.download,
        onTap: _busy ? null : () => _run(_import),
      ),
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_packs.warning case final message?) Text(message, style: PaText.caption.copyWith(color: t.amber)),
        RowGroup(
          children: [
            PaRow(
              title: '默认',
              subtitle: 'PA 内置',
              leading: const _Cover(null, size: 42),
              trailing: active == null
                  ? _currentTag(t)
                  : PaButton('恢复默认', kind: BtnKind.text, onTap: _busy ? null : () => _run(_packs.restore)),
            ),
            PaRow(
              title: '像素猫',
              subtitle: '示例包 · 可离线预览',
              leading: const AgentAvatar(path: null, size: 42, radius: 12),
              onTap: _busy ? null : () => _run(() async => _preview(await _packs.example())),
            ),
          ],
        ),
        SectionLabel('已安装 · ${_packs.installed.length}'),
        if (_packs.installed.isEmpty)
          PaCard(
            child: Text('还没有安装材质包。试试像素猫，或导入 ZIP 预览。', style: PaText.body.copyWith(color: t.text2)),
          ),
        for (final info in _packs.installed)
          PaCard(
            key: ValueKey(info.uid),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _Cover(info.preview),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(info.name, style: PaText.name.copyWith(color: t.ink)),
                          Text(
                            [
                              if (info.author.isNotEmpty) info.author,
                              info.version,
                              if (info.format == 1) '旧版纹理',
                            ].join(' · '),
                            style: PaText.caption.copyWith(color: t.muted),
                          ),
                          if (info.uid == active?.uid) ...[const SizedBox(height: 6), _currentTag(t)],
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    PaButton(
                      info.uid == active?.uid ? '预览' : '预览并切换',
                      onTap: _busy ? null : () => _run(() async => _preview(await _packs.preview(info))),
                    ),
                    PaButton('导出', kind: BtnKind.text, onTap: _busy ? null : () => _run(() => _export(info))),
                    PaButton(
                      '删除',
                      kind: BtnKind.text,
                      fg: t.danger,
                      onTap: _busy ? null : () => _run(() => _delete(info)),
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _currentTag(PaTokens t) => TagChip('使用中', icon: PaIcons.check, fg: t.accent, bg: t.accentSoft);
}

class _Preview extends StatefulWidget {
  const _Preview({required this.pack, required this.current, required this.installed});
  final PackPreview pack;
  final bool current;
  final bool installed;

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  int _page = 0;
  bool? _dark;
  bool _offline = false;
  AudioPlayer? _player;

  @override
  void dispose() {
    unawaited(_player?.dispose());
    super.dispose();
  }

  Future<void> _listen(File sound) async {
    final player = _player ??= AudioPlayer();
    try {
      await player.stop();
      if (!mounted) return;
      await player.play(DeviceFileSource(sound.path), ctx: AudioContextConfig(respectSilence: true).build());
    } on Exception {
      if (mounted) _notice(context, '无法试听这个声音');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pack = widget.pack;
    final t = PaTokens.of(context);
    final dark = _dark ?? t.isDark;
    final skin = dark ? pack.dark : pack.light;
    final theme = buildTheme(
      brightness: dark ? Brightness.dark : Brightness.light,
      accentIndex: PaAppearance.from(PaScope.read(context)).accentIndex,
      skin: skin,
    );
    final info = pack.info;
    final sounds = skin.sounds;
    return Scaffold(
      backgroundColor: t.card,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
              child: Row(
                children: [
                  RoundButton(icon: PaIcons.close, label: '取消预览', onTap: () => Navigator.pop(context)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          info.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PaText.name.copyWith(color: t.ink),
                        ),
                        Text(
                          ['预览', if (info.author.isNotEmpty) info.author, info.version].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PaText.caption.copyWith(color: t.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  PaButton(
                    widget.current
                        ? '完成'
                        : widget.installed
                        ? '应用'
                        : '安装并应用',
                    kind: BtnKind.primary,
                    onTap: () => Navigator.pop(context, !widget.current),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Segmented(
                label: '预览页面',
                options: const ['对话', '看板', '设置'],
                selected: _page,
                onSelect: (i) => setState(() => _page = i),
              ),
            ),
            if (pack.warnings.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 66),
                  child: SingleChildScrollView(
                    child: Text(pack.warnings.join('\n'), style: PaText.caption.copyWith(color: t.amber)),
                  ),
                ),
              ),
            // Keep the actual application controls outside the candidate theme.
            Expanded(
              child: Theme(
                data: theme,
                child: Material(
                  type: MaterialType.transparency,
                  textStyle: theme.textTheme.bodyMedium,
                  child: _Scene(page: _page, offline: _offline),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Segmented(
                      label: '显示模式',
                      options: const ['浅色', '深色'],
                      selected: dark ? 1 : 0,
                      onSelect: (i) => setState(() => _dark = i == 1),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text('离线', style: PaText.caption.copyWith(color: t.text2)),
                  const SizedBox(width: 6),
                  PaSwitch(label: '离线预览', value: _offline, onChanged: (v) => setState(() => _offline = v)),
                  if (sounds.isNotEmpty)
                    PopupMenuButton<File>(
                      tooltip: '试听提示音',
                      icon: PaIcon(PaIcons.speaker, color: t.ink),
                      onSelected: _listen,
                      itemBuilder: (_) => [
                        for (final (id, label) in [('message', '消息'), ('call', '来电'), ('gentle', '轻声来电')])
                          if (sounds[id] case final file?) PopupMenuItem(value: file, child: Text('试听$label')),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// No live data, pending approvals, or input handlers enter a pack preview.
class _Scene extends StatelessWidget {
  const _Scene({required this.page, required this.offline});
  final int page;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return PaBackdrop(
      page: const ['home', 'dashboard', 'settings'][page],
      variant: offline ? Backdrop.offline : Backdrop.primary,
      child: SingleChildScrollView(
        key: ValueKey(page),
        padding: const EdgeInsets.all(16),
        child: IgnorePointer(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  AgentAvatar(path: null, size: 40, grey: offline),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('像素猫', style: PaText.name.copyWith(color: t.ink)),
                  ),
                  TagChip(
                    offline ? '离线' : '在线',
                    fg: offline ? t.text2 : t.greenText,
                    bg: offline ? t.fill : t.greenSoft,
                    icon: offline ? PaIcons.wifiOff : null,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ...switch (page) {
                0 => _chat(t),
                1 => _board(t),
                _ => _settings(t),
              },
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _chat(PaTokens t) => [
    HerMessage(
      item: ThreadItem(
        id: 'preview',
        ord: 0,
        type: ItemType.deliver,
        at: '',
        data: const DeliverFrame(
          seq: 1,
          key: 'preview',
          text: '河边的晚樱开了。\n沿着小路往北走，过了石桥就能看见一整排粉色的树。',
          kind: DeliverKind.reply,
          tier: 2,
          at: '',
        ).toJson(),
      ),
      buttons: const [],
    ),
    MyMessage(
      item: ThreadItem(
        id: 'out:preview',
        ord: 1,
        type: ItemType.outgoing,
        at: '',
        accepted: !offline,
        data: const MessageFrame(clientId: 'preview', text: '周六去吧！').toJson(),
      ),
      offline: offline,
    ),
    if (!offline) const TypingBubble(),
    const SizedBox(height: 10),
    HeroCard(
      tone: offline ? HeroTone.offline : HeroTone.waiting,
      tag: offline ? '重连后可处理' : '等你确认',
      tagIcon: offline ? PaIcons.wifiOff : PaIcons.clock,
      title: '把路线发给小林？',
      actions: [
        PaButton('确认', kind: BtnKind.heroPrimary, onTap: offline ? null : () {}),
        PaButton('取消', kind: BtnKind.heroSecondary, onTap: offline ? null : () {}),
      ],
    ),
    const SizedBox(height: 18),
    PaComposerSurface(
      child: Row(
        children: [
          Expanded(
            child: Text('我还想去…', style: PaText.input.copyWith(color: t.ink)),
          ),
          RoundButton(icon: PaIcons.arrowUp, label: '发送', fg: t.onInk, bg: t.ink, onTap: () {}),
        ],
      ),
    ),
  ];

  List<Widget> _board(PaTokens t) => [
    const BigTitle('周六', '2 件事'),
    const SizedBox(height: 16),
    PaCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('09:30  ·  日程', style: PaText.caption.copyWith(color: t.accent)),
          const SizedBox(height: 6),
          Text('在石桥边碰面', style: PaText.heroTitle.copyWith(color: t.ink)),
          const SizedBox(height: 16),
          PaButton('查看路线', kind: BtnKind.primary, onTap: () {}),
        ],
      ),
    ),
    const SizedBox(height: 14),
    RowGroup(
      children: [
        PaRow(
          title: '带上相机',
          subtitle: '出发前提醒',
          leading: PaIcon(PaIcons.camera, color: t.accent),
        ),
      ],
    ),
  ];

  List<Widget> _settings(PaTokens t) => [
    const BigTitle('设置', null),
    const SizedBox(height: 16),
    RowGroup(
      children: [
        PaRow(title: '外观', disc: (PaIcons.palette, Disc.indigo), chevron: true),
        PaRow(title: '声音', disc: (PaIcons.speaker, Disc.green), chevron: true),
        PaRow(title: '连接与配对', subtitle: offline ? '等待重连' : '已连接', disc: (PaIcons.link, Disc.grey), chevron: true),
      ],
    ),
    const SizedBox(height: 14),
    RowGroup(
      children: [
        PaRow(
          title: '消息通知',
          trailing: PaSwitch(value: true, onChanged: (_) {}),
        ),
        PaRow(
          title: '解除配对',
          titleStyle: PaText.body.copyWith(color: t.danger),
        ),
      ],
    ),
  ];
}
