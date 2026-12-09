// Thread rows: her messages (reply / notice / briefing), the user's messages,
// reply chips, attachments, approval traces.

import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../protocol/frames.dart';
import '../../state/pa_controller.dart';
import '../../store/thread_store.dart';
import '../../util/mime.dart';
import '../app.dart';
import '../format.dart';
import '../theme.dart';
import 'common.dart';

MarkdownStyleSheet paMarkdown({double fontSize = 15, Color color = Pa.ink}) {
  final base = TextStyle(fontSize: fontSize, height: (fontSize + 7) / fontSize, color: color);
  return MarkdownStyleSheet(
    p: base,
    a: base.copyWith(color: color == Pa.ink ? Pa.indigo : color, decoration: TextDecoration.underline),
    strong: const TextStyle(fontWeight: FontWeight.w600),
    em: const TextStyle(fontStyle: FontStyle.italic),
    del: const TextStyle(decoration: TextDecoration.lineThrough),
    code: base.copyWith(
      fontFamily: 'monospace',
      fontSize: fontSize - 2,
      backgroundColor: color == Pa.ink ? Pa.fill : const Color(0x33FFFFFF),
    ),
    h1: base.copyWith(fontSize: fontSize + 5, fontWeight: FontWeight.w600),
    h2: base.copyWith(fontSize: fontSize + 3, fontWeight: FontWeight.w600),
    h3: base.copyWith(fontSize: fontSize + 1, fontWeight: FontWeight.w600),
    h4: base.copyWith(fontWeight: FontWeight.w600),
    h5: base.copyWith(fontWeight: FontWeight.w600),
    h6: base.copyWith(fontWeight: FontWeight.w600),
    listBullet: base,
    blockquote: base.copyWith(color: Pa.muted),
    blockquoteDecoration: const BoxDecoration(border: Border(left: BorderSide(color: Pa.chipBorder, width: 3))),
    blockquotePadding: const EdgeInsets.only(left: 10),
    codeblockDecoration: BoxDecoration(color: Pa.fill, borderRadius: BorderRadius.circular(10)),
    codeblockPadding: const EdgeInsets.all(10),
    horizontalRuleDecoration: const BoxDecoration(border: Border(top: BorderSide(color: Pa.divider, width: 1))),
    blockSpacing: 8,
    tableBody: base,
    tableHead: base.copyWith(fontWeight: FontWeight.w600),
  );
}

class PaMarkdown extends StatelessWidget {
  const PaMarkdown(this.text, {super.key, this.fontSize = 15, this.color = Pa.ink});
  final String text;
  final double fontSize;
  final Color color;
  @override
  Widget build(BuildContext context) => MarkdownBody(
        data: text,
        styleSheet: paMarkdown(fontSize: fontSize, color: color),
        softLineBreak: true,
        // Links are shown, not followed: v1 has no browser hand-off.
        onTapLink: (text, href, title) {},
        // No remote images inside text: they would bypass the token rules.
        imageBuilder: (uri, title, alt) => Text(alt ?? '[图片]', style: const TextStyle(color: Pa.muted)),
      );
}

/// Her message. [showButtons] is false on all but the last part of a split
/// deliver (key, key#2, …) so the chips follow the whole text.
class HerMessage extends StatelessWidget {
  const HerMessage({super.key, required this.item, required this.buttons, this.continued = false});
  final ThreadItem item;

  /// Buttons to show under this bubble (from the first part of a split message).
  final List<FrameButton> buttons;

  /// A follow-up part of a split message: no label, tighter top.
  final bool continued;

  @override
  Widget build(BuildContext context) {
    final d = item.deliver;
    final t = item.time;
    final width = MediaQuery.sizeOf(context).width;
    final Widget bubble;
    switch (d.kind) {
      case DeliverKind.briefing:
        bubble = Container(
          constraints: BoxConstraints(maxWidth: (width - 40).clamp(200, 320)),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          decoration: const BoxDecoration(
            color: Pa.card,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(6),
              topRight: Radius.circular(22),
              bottomLeft: Radius.circular(22),
              bottomRight: Radius.circular(22),
            ),
            boxShadow: Pa.softShadow,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (d.text.isNotEmpty) PaMarkdown(d.text, fontSize: 16),
              _Attachments(item: item),
            ],
          ),
        );
      case DeliverKind.notice:
      case DeliverKind.reply:
        final notice = d.kind == DeliverKind.notice && !continued;
        final (label, labelColor) = switch (d.tier) {
          4 => (d.callExpiresAt == null ? '急事' : '语音来电', Pa.danger),
          3 => ('要你拍板', Pa.amber),
          _ => ('她找你', Pa.indigo),
        };
        bubble = Container(
          constraints: BoxConstraints(maxWidth: (width - 80).clamp(200, 300)),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Pa.card,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(6),
              topRight: Radius.circular(20),
              bottomLeft: Radius.circular(20),
              bottomRight: Radius.circular(20),
            ),
            border: notice && d.tier >= 3 ? Border.all(color: d.tier == 4 ? const Color(0xFFF5C9C2) : Pa.amberBorder) : null,
            boxShadow: notice ? Pa.cardShadow : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (notice)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    t == null ? label : '$label · ${hm(t)}',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: labelColor),
                  ),
                ),
              if (d.text.isNotEmpty) PaMarkdown(d.text),
              if ((DateTime.tryParse(d.callExpiresAt ?? '')?.isAfter(DateTime.now()) ?? false))
                TextButton(onPressed: () => PaScope.read(context).openCall(item.id), child: const Text('接听')),
              _Attachments(item: item),
            ],
          ),
        );
    }
    return Padding(
      padding: EdgeInsets.only(top: continued ? 2 : 6, bottom: 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Align(alignment: Alignment.centerLeft, child: bubble),
          if (buttons.isNotEmpty) ...[
            const SizedBox(height: 10),
            ReplyChips(itemKey: _baseKey(item.id), buttons: buttons, chosen: _chosenFor(context)),
          ],
        ],
      ),
    );
  }

  String? _chosenFor(BuildContext context) {
    final base = _baseKey(item.id);
    if (base == item.id) return item.chosenButton;
    return PaScope.read(context).store.item(base)?.chosenButton;
  }
}

/// `key#2` → `key`.
String _baseKey(String key) {
  final m = RegExp(r'^(.*)#\d+$').firstMatch(key);
  return m == null ? key : m.group(1)!;
}

String baseKeyOf(String key) => _baseKey(key);

class ReplyChips extends StatelessWidget {
  const ReplyChips({super.key, required this.itemKey, required this.buttons, this.chosen});
  final String itemKey;
  final List<FrameButton> buttons;
  final String? chosen;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final b in buttons)
          _Chip(
            button: b,
            picked: chosen == b.id,
            onTap: chosen != null ? null : () => c.pressButton(itemKey, b.id),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.button, required this.picked, this.onTap});
  final FrameButton button;
  final bool picked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final primary = button.style == ButtonTone.primary;
    final danger = button.style == ButtonTone.danger;
    final Color bg = picked ? Pa.indigoSoft : (primary ? Pa.ink : const Color(0xB3FFFFFF));
    final Color fg = picked ? Pa.indigo : (primary ? Colors.white : (danger ? Pa.danger : Pa.indigo));
    final disabled = onTap == null && !picked;
    return Opacity(
      opacity: disabled ? .45 : 1,
      child: Material(
        color: bg,
        shape: StadiumBorder(side: primary && !picked ? BorderSide.none : const BorderSide(color: Pa.chipBorder)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (picked) ...[const Icon(Icons.check_rounded, size: 16, color: Pa.indigo), const SizedBox(width: 4)],
                Flexible(
                  child: Text(
                    button.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 14, color: fg, fontWeight: primary ? FontWeight.w600 : FontWeight.w400),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class MyMessage extends StatelessWidget {
  const MyMessage({super.key, required this.item, required this.offline});
  final ThreadItem item;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final m = item.outgoing;
    final queued = !item.accepted;
    final width = MediaQuery.sizeOf(context).width;
    final bg = queued && offline ? Pa.offlineBubble : Pa.ink;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (m.attachments.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: _Attachments(item: item, mine: true),
            ),
          if (m.text.isNotEmpty)
            Container(
              constraints: BoxConstraints(maxWidth: (width - 120).clamp(180, 260)),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(20),
                  topRight: Radius.circular(20),
                  bottomLeft: Radius.circular(20),
                  bottomRight: Radius.circular(6),
                ),
              ),
              child: Text(m.text, style: const TextStyle(fontSize: 15, height: 22 / 15, color: Colors.white)),
            ),
          if (queued)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.schedule_rounded, size: 12, color: Pa.faint),
                  const SizedBox(width: 4),
                  Text(offline ? '连上就发给她' : '发送中', style: const TextStyle(fontSize: 12, color: Pa.faint)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Attachments extends StatelessWidget {
  const _Attachments({required this.item, this.mine = false});
  final ThreadItem item;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final list = item.type == ItemType.outgoing ? item.outgoing.attachments : item.deliver.attachments;
    if (list.isEmpty) return const SizedBox.shrink();
    final c = PaScope.read(context);
    final local = item.localPaths;
    return Padding(
      padding: EdgeInsets.only(top: mine ? 0 : 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        alignment: mine ? WrapAlignment.end : WrapAlignment.start,
        children: [
          for (final a in list)
            if (a.kind == 'image')
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220, maxHeight: 240),
                  child: local[a.id] != null && File(local[a.id]!).existsSync()
                      ? Image.file(File(local[a.id]!), fit: BoxFit.cover)
                      : Image.network(
                          c.fileUrl(a.id).toString(),
                          headers: c.authHeaders,
                          fit: BoxFit.cover,
                          errorBuilder: (_, _, _) => _FileChip(a: a, mine: mine),
                        ),
                ),
              )
            else if (a.kind == 'voice')
              _VoiceChip(key: ValueKey(a.id), attachment: a, path: local[a.id])
            else
              _FileChip(a: a, mine: mine),
        ],
      ),
    );
  }
}

class _VoiceChip extends StatefulWidget {
  const _VoiceChip({super.key, required this.attachment, this.path});
  final Attachment attachment;
  final String? path;

  @override
  State<_VoiceChip> createState() => _VoiceChipState();
}

class _VoiceChipState extends State<_VoiceChip> {
  final AudioPlayer _player = AudioPlayer();
  bool _loading = false;

  Future<void> _toggle() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      if (_player.state == PlayerState.playing) {
        await _player.pause();
      } else if (_player.state == PlayerState.paused) {
        await _player.resume();
      } else {
        final c = PaScope.read(context);
        final path = widget.path;
        final source = path != null && File(path).existsSync()
            ? DeviceFileSource(path, mimeType: widget.attachment.mime)
            : BytesSource(await c.downloadAttachment(widget.attachment.id), mimeType: widget.attachment.mime);
        if (mounted) await _player.play(source);
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('语音暂时无法播放')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<PlayerState>(
        stream: _player.onPlayerStateChanged,
        initialData: _player.state,
        builder: (_, state) => OutlinedButton.icon(
          onPressed: _loading ? null : _toggle,
          icon: Icon(state.data == PlayerState.playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
          label: Text(state.data == PlayerState.playing ? '暂停' : '播放语音'),
        ),
      );
}

class _FileChip extends StatelessWidget {
  const _FileChip({required this.a, required this.mine});
  final Attachment a;
  final bool mine;
  @override
  Widget build(BuildContext context) => Container(
        constraints: const BoxConstraints(maxWidth: 240),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: mine ? Pa.card : Pa.fill,
          borderRadius: BorderRadius.circular(14),
          boxShadow: mine ? Pa.cardShadow : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(a.kind == 'voice' ? Icons.graphic_eq_rounded : Icons.insert_drive_file_outlined, size: 18, color: Pa.muted),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(a.name ?? (a.kind == 'voice' ? '语音' : '文件'),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                  if (a.size != null) Text(humanSize(a.size), style: const TextStyle(fontSize: 12, color: Pa.faint)),
                ],
              ),
            ),
          ],
        ),
      );
}

/// Trace left in the thread when an approval ends.
class ApprovalTrace extends StatelessWidget {
  const ApprovalTrace({super.key, required this.item});
  final ThreadItem item;

  @override
  Widget build(BuildContext context) {
    final title = item.data.isEmpty ? '' : item.approval.title;
    final (text, bg, fg, check) = switch (item.approvalState) {
      ApprovalState.approved => ('你同意了', const Color(0x1F34C759), Pa.greenText, true),
      ApprovalState.rejected => ('你没同意', const Color(0x0F15161E), const Color(0xFF4A4B5A), false),
      ApprovalState.handledElsewhere => ('已在别处处理', const Color(0x0F15161E), const Color(0xFF4A4B5A), false),
      ApprovalState.expired => ('过期了', const Color(0x0F15161E), const Color(0xFF4A4B5A), false),
      null => ('你收起了', const Color(0x0F15161E), const Color(0xFF4A4B5A), false),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width - 60),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (check) ...[Icon(Icons.check_rounded, size: 14, color: fg), const SizedBox(width: 6)],
              Flexible(
                child: Text(
                  title.isEmpty ? text : '$text · $title',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TypingBubble extends StatelessWidget {
  const TypingBubble({super.key});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            decoration: const BoxDecoration(
              color: Pa.card,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(6),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(20),
              ),
            ),
            child: const TypingDots(size: 6, color: Pa.faint),
          ),
        ),
      );
}

/// Builds the visual rows of the thread from store items.
List<Widget> buildThreadRows(BuildContext context, PaController c, List<ThreadItem> items) {
  final rows = <Widget>[];
  final now = DateTime.now();
  DateTime? prevTime;
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    final t = it.time;
    final continued = it.type == ItemType.deliver && _baseKey(it.id) != it.id;
    if (t != null && !continued && (prevTime == null || t.difference(prevTime).inMinutes.abs() >= 10)) {
      rows.add(CenterNote(dayTimeLabel(t, now)));
    }
    if (t != null) prevTime = t;
    switch (it.type) {
      case ItemType.deliver:
        // Chips go under the last part of a split message.
        final base = _baseKey(it.id);
        final next = i + 1 < items.length ? items[i + 1] : null;
        final nextIsPart = next != null && next.type == ItemType.deliver && _baseKey(next.id) == base && next.id != base;
        List<FrameButton> buttons = const [];
        if (!nextIsPart) {
          buttons = base == it.id ? it.deliver.buttons : (c.store.item(base)?.deliver.buttons ?? const []);
        }
        rows.add(HerMessage(key: ValueKey(it.id), item: it, buttons: buttons, continued: continued));
      case ItemType.outgoing:
        rows.add(MyMessage(key: ValueKey(it.id), item: it, offline: c.isOffline));
      case ItemType.approval:
        rows.add(ApprovalTrace(key: ValueKey(it.id), item: it));
    }
  }
  return rows;
}
