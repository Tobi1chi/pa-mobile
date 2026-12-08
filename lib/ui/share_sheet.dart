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

  Future<void> _send() async {
    final c = PaScope.read(context);
    setState(() => _sending = true);
    try {
      await c.sendMessage(_compose(), files: _files);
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

  void _toComposer() {
    ComposerFill.target.value = (_compose(), _files);
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final p = widget.payload;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: 6),
            Row(
              children: [
                AgentAvatar(path: c.avatarPath, size: 36),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('分享给${c.agentName}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消', style: TextStyle(fontSize: 15, color: Pa.muted)),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _Preview(payload: p),
            const SizedBox(height: 16),
            const Text('想让她', style: TextStyle(fontSize: 13, color: Pa.muted)),
            const SizedBox(height: 10),
            Row(
              children: [
                for (final (i, label, icon) in [
                  (_Intent.remember, '记住', Icons.bookmark_border_rounded),
                  (_Intent.remind, '稍后提醒', Icons.notifications_none_rounded),
                  (_Intent.handle, '帮我处理', Icons.auto_awesome_outlined),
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
              ],
            ),
            const SizedBox(height: 16),
            const Text('备注', style: TextStyle(fontSize: 13, color: Pa.muted)),
            const SizedBox(height: 8),
            TextField(
              controller: _note,
              minLines: 1,
              maxLines: 4,
              style: const TextStyle(fontSize: 15, height: 22 / 15),
              decoration: InputDecoration(
                filled: true,
                fillColor: Pa.card,
                hintText: '想跟她说的话（可以不写）',
                hintStyle: const TextStyle(color: Pa.placeholder),
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: Color(0xFFE4E4EC)),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: const BorderSide(color: Pa.ink),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Pill(
              label: _sending ? '正在发…' : '发给她',
              kind: PillKind.dark,
              height: 54,
              fontSize: 16,
              expand: true,
              onTap: _sending ? null : _send,
            ),
            const SizedBox(height: 4),
            Center(
              child: TextButton(
                onPressed: _sending ? null : _toComposer,
                child: const Text('放到输入框里再写', style: TextStyle(fontSize: 13, color: Pa.indigo)),
              ),
            ),
            Center(
              child: Text(
                widget.external ? '发完回到原来的 App，她会回你一句确认' : '她会回你一句确认',
                style: const TextStyle(fontSize: 12, color: Color(0xFF9A9BAA)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IntentTile extends StatelessWidget {
  const _IntentTile({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: Pa.card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: selected ? Pa.ink : const Color(0xFFE4E4EC), width: selected ? 2 : 1),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: onTap,
            child: SizedBox(
              height: 72,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 20, color: Pa.ink),
                  const SizedBox(height: 6),
                  Text(label,
                      style: TextStyle(fontSize: 14, fontWeight: selected ? FontWeight.w600 : FontWeight.w400)),
                ],
              ),
            ),
          ),
        ),
      );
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
                ? Image.file(File(img.path), width: 64, height: 64, fit: BoxFit.cover)
                : Container(
                    width: 64,
                    height: 64,
                    color: Pa.indigoSoft,
                    child: Icon(payload.files.isEmpty ? Icons.notes_rounded : Icons.insert_drive_file_outlined,
                        color: Pa.indigo),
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
                    style: const TextStyle(fontSize: 15, height: 21 / 15, fontWeight: FontWeight.w600)),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: Pa.faint)),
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
