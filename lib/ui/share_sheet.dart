// Share target sheet (NewShare): content shared from another app lands here,
// over the thread. Sending goes through the same path as the composer.

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../share/share_channel.dart';
import '../state/pa_controller.dart';
import '../util/mime.dart';
import 'app.dart';
import 'theme.dart';
import 'widgets/common.dart';

/// Hands shared content to the composer ("放到输入框里").
abstract final class ComposerFill {
  static final ValueNotifier<(String?, List<OutgoingFile>)?> target = ValueNotifier(null);
}

Future<void> showShareSheet(BuildContext context, SharePayload payload, {bool external = true}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x6B141423),
      builder: (_) => ShareSheet(payload: payload, external: external),
    );

enum _Intent { remember, remind, handle }

class ShareSheet extends StatefulWidget {
  const ShareSheet({super.key, required this.payload, this.external = true});
  final SharePayload payload;
  final bool external;
  @override
  State<ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<ShareSheet> {
  _Intent? _intent;
  final _note = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  List<OutgoingFile> get _files => [
        for (final f in widget.payload.files)
          OutgoingFile(
            path: f.path,
            mime: f.mime == 'application/octet-stream' && f.name != null ? mimeForName(f.name!) : f.mime,
            name: f.name,
            size: f.size,
          ),
      ];

  /// The three choices only pre-fill the sentence; she decides what to do.
  String _compose() {
    final parts = <String>[];
    final lead = switch (_intent) {
      _Intent.remember => '帮我记住这个。',
      _Intent.remind => '稍后提醒我看这个。',
      _Intent.handle => '帮我处理一下这个。',
      null => '',
    };
    final note = _note.text.trim();
    if (lead.isNotEmpty || note.isNotEmpty) parts.add('$lead$note');
    final shared = [widget.payload.subject, widget.payload.text].whereType<String>().where((s) => s.trim().isNotEmpty);
    if (shared.isNotEmpty) parts.add(shared.join('\n'));
    return parts.join('\n\n');
  }

  Future<void> _send({bool inbox = false}) async {
    final c = PaScope.read(context);
    setState(() => _sending = true);
    try {
      if (inbox) {
        await c.queueFiles(_files);
      } else {
        await c.sendMessage(_compose(), files: _files);
      }
      if (!mounted) return;
      Navigator.pop(context);
      if (widget.external) await c.backToShareSource();
    } on SendException catch (e) {
      if (mounted) {
        setState(() => _sending = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final t = PaTokens.of(context);
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        decoration: BoxDecoration(
          color: t.isDark ? t.bg : const Color(0xFFF7F7FA),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
          boxShadow: const [BoxShadow(color: Color(0x33141428), blurRadius: 40, offset: Offset(0, -10))],
        ),
        padding: EdgeInsets.fromLTRB(20, 10, 20, 28 + bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 5,
                    decoration: BoxDecoration(color: const Color(0xFFCFCED8), borderRadius: BorderRadius.circular(3)),
                  ),
                ),
                const SizedBox(height: 16),
                Row(children: [
                  AgentAvatar(path: c.avatarPath, size: 36, radius: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text('分享给${c.agentName}',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: t.ink)),
                  ),
                  PaButton('取消', kind: BtnKind.text, fontSize: 15, fg: t.muted, onTap: () => Navigator.pop(context)),
                ]),
                const SizedBox(height: 16),
                _Preview(payload: widget.payload),
                const SizedBox(height: 16),
                Row(children: [
                  for (final (i, label, icon) in const [
                    (_Intent.remember, '记住', PaIcons.bookmark),
                    (_Intent.remind, '稍后提醒', PaIcons.bell),
                    (_Intent.handle, '帮我处理', PaIcons.spark),
                  ]) ...[
                    if (i != _Intent.remember) const SizedBox(width: 8),
                    Expanded(
                      child: _IntentTile(
                        label: label,
                        icon: icon,
                        selected: _intent == i,
                        onTap: () => setState(() => _intent = _intent == i ? null : i),
                      ),
                    ),
                  ],
                ]),
                const SizedBox(height: 16),
                Text('备注', style: TextStyle(fontSize: 13, color: t.muted)),
                const SizedBox(height: 8),
                TextField(
                  controller: _note,
                  minLines: 1,
                  maxLines: 4,
                  style: TextStyle(fontSize: 15, height: 22 / 15, color: t.ink),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: t.card,
                    hintText: '想跟她说的话（可以不写）',
                    hintStyle: TextStyle(color: t.placeholder),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(color: t.isDark ? t.hairline : const Color(0xFFE4E4EC)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(color: t.ink),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (_files.isNotEmpty && c.nativeActive) ...[
                  PaButton('只保存到电脑', onTap: _sending ? null : () => _send(inbox: true)),
                  const SizedBox(height: 8),
                ],
                PaButton(
                  '发送',
                  kind: BtnKind.primary,
                  height: 54,
                  fontSize: 16,
                  expand: true,
                  shadow: true,
                  busy: _sending,
                  onTap: _sending ? null : _send,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _IntentTile extends StatelessWidget {
  const _IntentTile({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final PaIconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          height: 72,
          transform: Matrix4.translationValues(0, selected ? -2 : 0, 0),
          decoration: BoxDecoration(
            color: selected ? t.card : t.fill,
            borderRadius: BorderRadius.circular(18),
            boxShadow: selected
                ? const [
                    BoxShadow(color: Color(0x0D141428), blurRadius: 2, offset: Offset(0, 1)),
                    BoxShadow(color: Color(0x2928285A), blurRadius: 24, offset: Offset(0, 10)),
                  ]
                : const [],
          ),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            PaIcon(icon, size: 20, color: t.ink),
            const SizedBox(height: 6),
            Text(label,
                style: TextStyle(fontSize: 14, color: t.ink, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
          ]),
        ),
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview({required this.payload});
  final SharePayload payload;
  @override
  Widget build(BuildContext context) {
    final img = payload.files.where((f) => f.isImage).firstOrNull;
    final title = payload.subject ??
        (payload.files.isNotEmpty
            ? (payload.files.length == 1 ? (payload.files.first.name ?? '1 个文件') : '${payload.files.length} 个文件')
            : (payload.text ?? ''));
    final sub = payload.files.isEmpty
        ? (payload.subject != null ? (payload.text ?? '') : _hostOf(payload.text))
        : payload.files.map((f) => humanSize(f.size)).where((s) => s.isNotEmpty).join(' · ');
    return PaCard(
      radius: 18,
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: img != null
                ? Image(
                    image: ResizeImage(FileImage(File(img.path)), width: 192),
                    width: 64,
                    height: 64,
                    fit: BoxFit.cover,
                  )
                : Container(
                    width: 64,
                    height: 64,
                    color: Pa.indigoSoft,
                    child: Center(
                      child: PaIcon(payload.files.isEmpty ? PaIcons.link : PaIcons.file, size: 24, color: Pa.indigo),
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15, height: 21 / 15, fontWeight: FontWeight.w600, color: PaTokens.of(context).ink)),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: PaTokens.of(context).muted)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _hostOf(String? text) {
    if (text == null) return '';
    final m = RegExp(r'https?://([^/\s]+)').firstMatch(text);
    return m?.group(1) ?? '';
  }
}
