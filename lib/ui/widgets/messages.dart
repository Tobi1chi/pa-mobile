// Thread rows (§3.1 对话线): her bubbles and the numbered briefing card, the
// user's bubbles, quick replies, approval receipts and attachments.
//
// Rows are described by lightweight [RowSpec]s computed once per store
// revision; widgets are only built for rows the ListView actually shows.

import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';

import '../../media/voice_note.dart';
import '../../protocol/frames.dart';
import '../../state/pa_controller.dart';
import '../../store/thread_store.dart';
import '../../util/mime.dart';
import '../app.dart';
import '../format.dart';
import '../image_viewer.dart';
import '../links.dart';
import '../message_actions.dart';
import '../theme.dart';
import '../transfers_screen.dart';
import 'common.dart';

export '../../notify/tier_policy.dart' show plainText;

MarkdownStyleSheet paMarkdown(PaTokens t, {double fontSize = 15, double? lineHeight, Color? color}) {
  final fg = color ?? t.ink;
  final base = TextStyle(
    fontFamily: 'Inter',
    fontFamilyFallback: paFontFallback,
    fontSize: fontSize,
    height: (lineHeight ?? fontSize + 7) / fontSize,
    color: fg,
  );
  return MarkdownStyleSheet(
    p: base,
    a: base.copyWith(color: fg == t.ink ? t.accent : fg, decoration: TextDecoration.underline),
    strong: const TextStyle(fontWeight: FontWeight.w600),
    em: const TextStyle(fontStyle: FontStyle.italic),
    del: const TextStyle(decoration: TextDecoration.lineThrough),
    code: base.copyWith(
      fontFamily: 'monospace',
      fontSize: fontSize - 2,
      backgroundColor: fg == t.ink ? t.fill : const Color(0x33FFFFFF),
    ),
    h1: base.copyWith(fontSize: fontSize + 5, fontWeight: FontWeight.w600),
    h2: base.copyWith(fontSize: fontSize + 3, fontWeight: FontWeight.w600),
    h3: base.copyWith(fontSize: fontSize + 1, fontWeight: FontWeight.w600),
    h4: base.copyWith(fontWeight: FontWeight.w600),
    h5: base.copyWith(fontWeight: FontWeight.w600),
    h6: base.copyWith(fontWeight: FontWeight.w600),
    listBullet: base,
    blockquote: base.copyWith(color: t.muted),
    blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: t.chipBorder, width: 3))),
    blockquotePadding: const EdgeInsets.only(left: 10),
    codeblockDecoration: BoxDecoration(color: t.fill, borderRadius: BorderRadius.circular(10)),
    codeblockPadding: const EdgeInsets.all(10),
    horizontalRuleDecoration: BoxDecoration(border: Border(top: BorderSide(color: t.divider, width: 1))),
    blockSpacing: 8,
    tableBody: base,
    tableHead: base.copyWith(fontWeight: FontWeight.w600),
  );
}

final _mdChars = RegExp(r'[*_`#\[\]>~|]|\n\s*\n|^\s*[-+]\s|^\s*\d+\.\s', multiLine: true);

/// Markdown body; plain strings skip the markdown parser entirely (most chat
/// lines), which keeps scrolling cheap.
class PaMarkdown extends StatelessWidget {
  const PaMarkdown(this.text, {super.key, this.fontSize = 15, this.lineHeight, this.color});
  final String text;
  final double fontSize;
  final double? lineHeight;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    if (!_mdChars.hasMatch(text) && !hasBareUrl(text)) {
      return Text(text,
          style: TextStyle(fontSize: fontSize, height: (lineHeight ?? fontSize + 7) / fontSize, color: color ?? t.ink));
    }
    return MarkdownBody(
      data: text,
      styleSheet: paMarkdown(t, fontSize: fontSize, lineHeight: lineHeight, color: color),
      softLineBreak: true,
      onTapLink: (text, href, title) => unawaited(openLink(context, href)),
      inlineSyntaxes: [BareUrlSyntax(), LiteralTildeSyntax()],
      imageBuilder: (uri, title, alt) => Text(alt ?? '[图片]', style: TextStyle(color: t.muted)),
    );
  }
}

const _herRadius = BorderRadius.only(
  topLeft: Radius.circular(6),
  topRight: Radius.circular(22),
  bottomLeft: Radius.circular(22),
  bottomRight: Radius.circular(22),
);
const _myRadius = BorderRadius.only(
  topLeft: Radius.circular(22),
  topRight: Radius.circular(22),
  bottomLeft: Radius.circular(22),
  bottomRight: Radius.circular(6),
);

// ---------------------------------------------------------------------------
// Row specs

sealed class RowSpec {
  const RowSpec(this.key);
  final String key;
}

class StampRow extends RowSpec {
  const StampRow(super.key, this.label);
  final String label;
}

class HerRow extends RowSpec {
  const HerRow(super.key, {required this.item, required this.buttonsKey, required this.buttons, required this.continued, required this.dim});
  final ThreadItem item;

  /// Base key the quick replies answer (`key` for `key#2`).
  final String buttonsKey;
  final List<FrameButton> buttons;
  final bool continued;
  final bool dim;
}

class MyRow extends RowSpec {
  const MyRow(super.key, {required this.item, required this.dim});
  final ThreadItem item;
  final bool dim;
}

class ReceiptRow extends RowSpec {
  const ReceiptRow(super.key, this.item);
  final ThreadItem item;
}

final _partKey = RegExp(r'^(.*)#\d+$');

/// `key#2` → `key`.
String baseKeyOf(String key) {
  final m = _partKey.firstMatch(key);
  return m == null ? key : m.group(1)!;
}

/// Turns store items into display rows: time stamps every 10 minutes, quick
/// replies under the last part of a split message, yesterday dimmed.
List<RowSpec> buildRowSpecs(ThreadStore store, List<ThreadItem> items, DateTime now) {
  final rows = <RowSpec>[];
  final today = DateTime(now.year, now.month, now.day);
  final hasToday = items.isNotEmpty && (items.last.time?.isAfter(today) ?? false);
  DateTime? prev;
  for (var i = 0; i < items.length; i++) {
    final it = items[i];
    final t = it.time;
    final base = baseKeyOf(it.id);
    final continued = it.type == ItemType.deliver && base != it.id;
    if (t != null && !continued && (prev == null || t.difference(prev).inMinutes.abs() >= 10)) {
      rows.add(StampRow('ts-${it.id}', dayTimeLabel(t, now)));
    }
    if (t != null) prev = t;
    final dim = hasToday && t != null && t.isBefore(today);
    switch (it.type) {
      case ItemType.deliver:
        final next = i + 1 < items.length ? items[i + 1] : null;
        final nextIsPart = next != null && next.type == ItemType.deliver && next.id != base && baseKeyOf(next.id) == base;
        var buttons = const <FrameButton>[];
        if (!nextIsPart) {
          buttons = base == it.id ? it.deliver.buttons : (store.item(base)?.deliver.buttons ?? const []);
        }
        rows.add(HerRow(it.id, item: it, buttonsKey: base, buttons: buttons, continued: continued, dim: dim));
      case ItemType.outgoing:
        rows.add(MyRow(it.id, item: it, dim: dim));
      case ItemType.approval:
        rows.add(ReceiptRow(it.id, it));
    }
  }
  return rows;
}

Widget buildRow(BuildContext context, RowSpec spec, {required bool offline}) => switch (spec) {
      StampRow(:final label) => Padding(
          key: ValueKey(spec.key),
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: TimeStamp(label),
        ),
      HerRow() => HerMessage(
          key: ValueKey(spec.key),
          item: spec.item,
          buttons: spec.buttons,
          buttonsKey: spec.buttonsKey,
          continued: spec.continued,
          dim: spec.dim,
        ),
      MyRow() => MyMessage(key: ValueKey(spec.key), item: spec.item, offline: offline, dim: spec.dim),
      ReceiptRow() => ApprovalTrace(key: ValueKey(spec.key), item: spec.item),
    };

// ---------------------------------------------------------------------------
// Her messages

class HerMessage extends StatelessWidget {
  const HerMessage({
    super.key,
    required this.item,
    required this.buttons,
    String? buttonsKey,
    this.continued = false,
    this.dim = false,
  }) : buttonsKey = buttonsKey ?? '';

  final ThreadItem item;
  final List<FrameButton> buttons;
  final String buttonsKey;
  final bool continued;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final d = item.deliver;
    final briefing = d.kind == DeliverKind.briefing;
    final width = MediaQuery.sizeOf(context).width;
    final tint = t.skin?.components['bubble.agent']?.color;
    final ink = tint == null ? t.ink : legibleOn(tint, t.ink);
    final fg = dim ? t.ink.withValues(alpha: .5) : ink;
    final call = DateTime.tryParse(d.callExpiresAt ?? '');
    final bubble = Container(
      constraints: BoxConstraints(maxWidth: briefing ? (width - 72).clamp(220, 300) : (width - 92).clamp(200, 280)),
      padding: briefing ? const EdgeInsets.fromLTRB(16, 12, 16, 12) : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: paSurface(
        t, dim ? null : 'bubble.agent',
        color: dim ? t.card.withValues(alpha: .55) : t.card,
        radius: _herRadius,
        shadow: dim || (!briefing && d.kind == DeliverKind.reply) ? null : t.cardShadow,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (d.text.isNotEmpty)
            briefing ? _Briefing(text: d.text, color: fg) : PaMarkdown(d.text, color: fg, lineHeight: 22),
          if (call != null && call.isAfter(DateTime.now()) && PaScope.of(context).store.meta('call.handled.${item.id}') == null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: PaButton('接', kind: BtnKind.primary, height: 36, icon: PaIcons.phone,
                  onTap: () => PaScope.read(context).openCall(item.id)),
            ),
          _Attachments(item: item),
        ],
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: continued ? 4 : 6, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MessagePress(text: d.text, child: bubble),
          if (buttons.isNotEmpty) ...[
            const SizedBox(height: 12),
            ReplyChips(itemKey: buttonsKey.isEmpty ? baseKeyOf(item.id) : buttonsKey, buttons: buttons),
          ],
        ],
      ),
    );
  }
}

final _numbered = RegExp(r'^\s*(\d+)[.、)]\s+(.*)$');

/// Briefing card: intro line, then each "1. …" item with a numbered circle
/// tinted by what it needs from the user (§3.1).
class _Briefing extends StatelessWidget {
  const _Briefing({required this.text, required this.color});
  final String text;
  final Color color;

  static Tier _tierFor(String line) {
    if (line.contains('急')) return Tier.urgent;
    if (line.contains('等你') || line.contains('点头') || line.contains('同意') || line.contains('要你')) return Tier.remind;
    if (line.contains('记下') || line.contains('整理') || line.contains('做完')) return Tier.digest;
    return Tier.notify;
  }

  @override
  Widget build(BuildContext context) {
    final lines = text.split('\n');
    final blocks = <Widget>[];
    final para = StringBuffer();
    void flush() {
      final s = para.toString().trim();
      if (s.isNotEmpty) blocks.add(PaMarkdown(s, color: color, lineHeight: 23));
      para.clear();
    }

    for (final l in lines) {
      final m = _numbered.firstMatch(l);
      if (m == null) {
        para.writeln(l);
        continue;
      }
      flush();
      final tier = _tierFor(m.group(2)!);
      blocks.add(Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 22,
            height: 22,
            margin: const EdgeInsets.only(top: 1),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: tier.bg, shape: BoxShape.circle),
            child: Text(m.group(1)!, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tier.fg)),
          ),
          const SizedBox(width: 10),
          Expanded(child: PaMarkdown(m.group(2)!, color: color, lineHeight: 23)),
        ],
      ));
    }
    flush();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < blocks.length; i++) ...[if (i > 0) const SizedBox(height: 10), blocks[i]],
      ],
    );
  }
}

/// 快捷回答: indigo text, lavender outline, 36 high.
class ReplyChips extends StatelessWidget {
  const ReplyChips({super.key, required this.itemKey, required this.buttons, this.chosen});
  final String itemKey;
  final List<FrameButton> buttons;
  final String? chosen;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    final picked = chosen ?? c.store.item(itemKey)?.chosenButton;
    final t = PaTokens.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final b in buttons)
          if (picked == b.id)
            PaButton(b.label, kind: BtnKind.quick, height: 36, icon: PaIcons.check, bg: t.accentSoft, onTap: () {})
          else
            PaButton(
              b.label,
              kind: BtnKind.quick,
              height: 36,
              fg: b.style == ButtonTone.danger ? t.danger : null,
              onTap: picked != null ? null : () => c.pressButton(itemKey, b.id),
            ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// My messages

class MyMessage extends StatelessWidget {
  const MyMessage({super.key, required this.item, required this.offline, this.dim = false});
  final ThreadItem item;
  final bool offline;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final m = item.outgoing;
    final queued = !item.accepted;
    final width = MediaQuery.sizeOf(context).width;
    var bg = queued && offline ? t.offlineBubble : t.myBubble;
    if (dim) bg = bg.withValues(alpha: .5);
    final role = dim || (queued && offline) ? null : 'bubble.user';
    final tint = t.skin?.components[role]?.color;
    final fg = tint == null ? t.myBubbleFg : legibleOn(tint, t.myBubbleFg);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (m.attachments.isNotEmpty)
            Padding(padding: const EdgeInsets.only(bottom: 4), child: _Attachments(item: item, mine: true)),
          if (m.text.isNotEmpty)
            MessagePress(
              text: m.text,
              child: Container(
                constraints: BoxConstraints(maxWidth: (width - 120).clamp(180, 240)),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: paSurface(t, role, color: bg, radius: _myRadius),
                child: Text(m.text, style: PaText.body.copyWith(color: fg)),
              ),
            ),
          if (queued)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PaIcon(PaIcons.clock, size: 12, color: t.muted),
                  const SizedBox(width: 4),
                  Text(offline ? '待发送' : '发送中', style: PaText.label.copyWith(color: t.muted)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Receipts

/// What's left in the thread after an approval ends (§3.1 回执).
class ApprovalTrace extends StatelessWidget {
  const ApprovalTrace({super.key, required this.item});
  final ThreadItem item;

  static (String, bool) textFor(ThreadItem item) {
    final title = item.data.isEmpty ? '' : item.approval.title.replaceAll(RegExp(r'[？?]$'), '');
    return switch (item.approvalState) {
      ApprovalState.approved => (title.isEmpty ? '你同意了' : '你同意了 · $title', true),
      ApprovalState.rejected => ('没同意。她会问你要怎么改', false),
      ApprovalState.handledElsewhere => (title.isEmpty ? '已在别处处理' : '已在别处处理 · $title', false),
      ApprovalState.expired => (title.isEmpty ? '过期了' : '过期了 · $title', false),
      null => (title.isEmpty ? '你收起了' : '你收起了 · $title', false),
    };
  }

  @override
  Widget build(BuildContext context) {
    final (text, positive) = textFor(item);
    return Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: ReceiptPill(text, positive: positive));
  }
}

class TypingBubble extends StatelessWidget {
  const TypingBubble({super.key});
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
          decoration: paSurface(t, 'bubble.agent', color: t.card, radius: _herRadius),
          child: TypingDots(size: 6, color: t.muted),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Attachments

class _Attachments extends StatelessWidget {
  const _Attachments({required this.item, this.mine = false});
  final ThreadItem item;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final list = item.type == ItemType.outgoing ? item.outgoing.attachments : item.deliver.attachments;
    if (list.isEmpty) return const SizedBox.shrink();
    final local = item.localPaths;
    final dpr = MediaQuery.devicePixelRatioOf(context);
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
                borderRadius: BorderRadius.circular(16),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220, maxHeight: 240),
                  child: local[a.id] != null
                      ? _ImageTap(
                          image: FileImage(File(local[a.id]!)),
                          child: Image.file(
                            File(local[a.id]!),
                            fit: BoxFit.cover,
                            cacheWidth: (220 * dpr).round(),
                            errorBuilder: (_, _, _) => _AttachmentImage(key: ValueKey(a.id), attachment: a, mine: mine),
                          ),
                        )
                      : _AttachmentImage(key: ValueKey(a.id), attachment: a, mine: mine),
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

class _AttachmentImage extends StatefulWidget {
  const _AttachmentImage({super.key, required this.attachment, required this.mine});
  final Attachment attachment;
  final bool mine;
  @override
  State<_AttachmentImage> createState() => _AttachmentImageState();
}

class _AttachmentImageState extends State<_AttachmentImage> {
  late final _bytes = PaScope.read(context).downloadAttachment(widget.attachment.id);

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return FutureBuilder(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null) return _FileChip(a: widget.attachment, mine: widget.mine);
        final image = Image.memory(
          bytes,
          fit: BoxFit.cover,
          cacheWidth: (220 * dpr).round(),
          errorBuilder: (_, _, _) => _FileChip(a: widget.attachment, mine: widget.mine),
        );
        final savable = !widget.mine && widget.attachment.size != null && PaScope.of(context).nativeActive;
        return _ImageTap(
          image: MemoryImage(bytes),
          onSave: savable ? () => downloadToHub(this.context, widget.attachment) : null,
          child: image,
        );
      },
    );
  }
}

class _ImageTap extends StatelessWidget {
  const _ImageTap({required this.image, required this.child, this.onSave});
  final ImageProvider image;
  final Widget child;
  final VoidCallback? onSave;
  @override
  Widget build(BuildContext context) => Semantics(
        container: true,
        button: true,
        label: '查看图片',
        child: GestureDetector(onTap: () => showImageViewer(context, image, onSave: onSave), child: child),
      );
}

class _VoiceChip extends StatefulWidget {
  const _VoiceChip({super.key, required this.attachment, this.path});
  final Attachment attachment;
  final String? path;
  @override
  State<_VoiceChip> createState() => _VoiceChipState();
}

class _VoiceChipState extends State<_VoiceChip> {
  String get _length {
    final seconds = voiceNoteSeconds(widget.attachment.name);
    return seconds == null ? '语音' : '语音 $seconds″';
  }

  AudioPlayer? _player; // created on first tap: one native player per chip is costly
  bool _loading = false;
  bool _playing = false;
  StreamSubscription<PlayerState>? _sub;

  Future<void> _toggle() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final p = _player ??= AudioPlayer();
      _sub ??= p.onPlayerStateChanged.listen((s) {
        if (mounted) setState(() => _playing = s == PlayerState.playing);
      });
      if (p.state == PlayerState.playing) {
        await p.pause();
      } else if (p.state == PlayerState.paused) {
        await p.resume();
      } else {
        final c = PaScope.read(context);
        final path = widget.path;
        final source = path != null && File(path).existsSync()
            ? DeviceFileSource(path, mimeType: widget.attachment.mime)
            : BytesSource(await c.downloadAttachment(widget.attachment.id), mimeType: widget.attachment.mime);
        if (mounted) await p.play(source);
      }
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('语音暂时放不了')));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    final p = _player;
    if (p != null) unawaited(p.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PaButton(
        _playing ? '暂停' : _length,
        kind: BtnKind.outline,
        height: 40,
        icon: _playing ? PaIcons.pause : PaIcons.play,
        busy: _loading,
        onTap: _toggle,
      );
}

class _FileChip extends StatelessWidget {
  const _FileChip({required this.a, required this.mine});
  final Attachment a;
  final bool mine;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final chip = Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: mine ? t.card : t.fill,
        borderRadius: BorderRadius.circular(16),
        boxShadow: mine ? t.cardShadow : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          PaIcon(a.kind == 'voice' ? PaIcons.wave : PaIcons.file, size: 18, color: t.text2),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(a.name ?? (a.kind == 'voice' ? '语音' : '文件'),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, color: t.ink)),
                if (a.size != null) Text(humanSize(a.size), style: PaText.label.copyWith(color: t.muted)),
              ],
            ),
          ),
        ],
      ),
    );
    if (mine || a.size == null || !PaScope.of(context).nativeActive) return chip;
    return GestureDetector(
      onTap: () => downloadToHub(context, a),
      child: chip,
    );
  }
}

/// Kept for call sites that only need "is this one of mine".
bool isMine(PaController c, ThreadItem it) => it.type == ItemType.outgoing;
