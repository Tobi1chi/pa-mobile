// 等你卡 (the floating hero on 首屏, §3.1), its offline stand-in (§3.2), and
// 审批详情 (NewApproval, §3.8).

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../protocol/frames.dart';
import '../state/pa_controller.dart';
import '../store/thread_store.dart';
import 'app.dart';
import 'format.dart';
import 'theme.dart';
import 'ticker.dart';
import 'widgets/common.dart';
import 'widgets/hero.dart';
import 'widgets/messages.dart';

DateTime? _approvalDeadline(ApprovalFrame approval) => DateTime.tryParse(approval.expiresAt ?? '')?.toLocal();

bool _expired(ApprovalFrame approval) {
  final deadline = _approvalDeadline(approval);
  return deadline != null && !DateTime.now().isBefore(deadline);
}

/// "等你 · 28 分钟内" (card) / "等你 · 还剩 28 分钟" (sheet).
String waitLabel(ApprovalFrame a, {bool long = false}) {
  final exp = _approvalDeadline(a);
  if (exp == null) return '等你';
  final left = remaining(exp, DateTime.now());
  if (left == null) return '等你 · 到期了';
  return long ? '等你 · 还剩 $left' : '等你 · $left内';
}

/// Short form for the collapsed pill: "28 分钟".
String? waitShort(ApprovalFrame a) {
  final exp = _approvalDeadline(a);
  return exp == null ? null : remaining(exp, DateTime.now());
}

/// Inline buttons: the primary one first, at most two (the rest are in the sheet).
List<FrameButton> inlineButtons(List<FrameButton> all) {
  if (all.isEmpty) return const [];
  final primary = all.where((b) => b.style == ButtonTone.primary).firstOrNull ?? all.first;
  final other = all.where((b) => b != primary).firstOrNull;
  return [primary, ?other];
}

Future<bool> confirmDismiss(BuildContext context) async {
  final t = PaTokens.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('已经在别处处理了？', style: PaText.name.copyWith(color: t.ink)),
          content: Text('只是这台手机上不再显示，不会告诉她你的决定。', style: PaText.caption.copyWith(color: t.muted, height: 1.5)),
          actions: [
            PaButton('先留着', kind: BtnKind.text, fg: t.muted, onTap: () => Navigator.pop(ctx, false)),
            PaButton('收起', kind: BtnKind.text, fg: t.ink, onTap: () => Navigator.pop(ctx, true)),
          ],
        ),
      ) ??
      false;
}

// ---------------------------------------------------------------------------
// Body parsing: header fields (致 / 主题) and her reason (> quote)

final _field = RegExp(r'^\s*(?:\*\*)?(致|收件人|抄送|主题|To|Cc|Subject)(?:\*\*)?\s*[:：]?\s*(?:\*\*)?\s*(.+?)\s*$');
final _link = RegExp(r'\[([^\]]+)\]\((https?://[^)\s]+)\)|(https?://\S+)');

class ParsedApproval {
  ParsedApproval(String body, {this.title = ''}) {
    final lines = body.split('\n');
    var i = 0;
    while (i < lines.length && lines[i].trim().isEmpty) {
      i++;
    }
    while (i < lines.length) {
      final m = _field.firstMatch(lines[i]);
      if (m == null) break;
      fields.add((m.group(1)!, m.group(2)!.replaceAll('**', '')));
      i++;
      while (i < lines.length && lines[i].trim().isEmpty) {
        i++;
      }
    }
    final rest = <String>[];
    final quote = <String>[];
    for (final l in lines.skip(i)) {
      if (l.trimLeft().startsWith('>')) {
        quote.add(l.trimLeft().substring(1).trim());
      } else {
        rest.add(l);
      }
    }
    text = rest.join('\n').trim();
    final q = quote.join(' ').trim();
    if (q.isNotEmpty) {
      final m = _link.firstMatch(q);
      link = m == null ? null : Uri.tryParse(m.group(2) ?? m.group(3)!);
      reason = q.replaceAllMapped(_link, (m) => m.group(1) ?? '').trim();
    }
  }

  final String title;
  final List<(String, String)> fields = [];
  late final String text;
  String? reason;
  Uri? link;

  static final _salutation = RegExp(
      r'^(?:(?:您好|你好|大家好|各位好|hi|hello|hey)|(?:尊敬的|亲爱的|dear|hi|hello|hey)\s*.{1,20}|.{1,12}(?:您好|你好))[\s,，:：!！。.]*$',
      caseSensitive: false);

  /// The host writes a tool call's arguments as "**command**： …".
  static final _command = RegExp(r'^\*\*command\*\*\s*[:：]\s*(.+)$', multiLine: true);

  /// The host's title is often the first line of the body, cut short with "…".
  bool _repeatsTitle(String line) {
    final cut = title.endsWith('…');
    final head = (cut ? title.substring(0, title.length - 1) : title).trim();
    return head.isNotEmpty && (cut ? line.startsWith(head) : line == head);
  }

  /// Two lines for the hero: who it goes to, then the first line that says
  /// something (a greeting does not, nor does the title again). A shell call
  /// shows the command itself, since that is what gets approved.
  String? get summary {
    final command = _command.firstMatch(text)?.group(1)?.trim();
    if (command != null) return command;
    final lines = plainText(text).split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);
    final useful = lines.where((l) => !_salutation.hasMatch(l));
    final line = useful.where((l) => !_repeatsTitle(l)).firstOrNull ??
        reason ??
        (useful.isEmpty ? lines.firstOrNull : null);
    final to = fields.where((f) => const {'致', '收件人', 'To'}.contains(f.$1)).firstOrNull?.$2;
    final parts = [if (to != null) '致 $to', ?line];
    return parts.isEmpty ? null : parts.join('\n');
  }
}

// ---------------------------------------------------------------------------
// 等你卡

class WaitingHero extends StatelessWidget {
  const WaitingHero({
    super.key,
    required this.item,
    this.position = 1,
    this.total = 1,
    this.onNext,
    this.settled,
    this.onCollapse,
  });
  final ThreadItem item;

  /// "2/3" in the queue; [onNext] shows the following one.
  final int position;
  final int total;
  final VoidCallback? onNext;

  /// False right after this card replaced another one.
  final bool Function()? settled;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    final a = item.approval;
    final answered = item.chosenButton != null;
    final parsed = ParsedApproval(a.body, title: a.title);
    return EveryMinute(builder: (context) {
      final expired = _expired(a);
      final canAct = !answered && !expired && c.isOnline;
      final buttons = inlineButtons(a.buttons);
      final tag = answered ? '已回复 · 等她确认' : waitLabel(a);
      return HeroCard(
        tone: HeroTone.waiting,
        tag: tag,
        tagIcon: PaIcons.clock,
        title: a.title.isEmpty ? '有件事要你点头' : a.title,
        subtitle: parsed.summary,
        tagTrailing: total < 2
            ? null
            : Pressable(
                onTap: onNext,
                semanticLabel: '第 $position 件，共 $total 件，看下一件',
                child: Container(
                  height: 26,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(color: const Color(0x29FFFFFF), borderRadius: BorderRadius.circular(13)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('$position/$total',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
                    const SizedBox(width: 2),
                    const PaIcon(PaIcons.chevronRight, size: 14, color: Colors.white),
                  ]),
                ),
              ),
        avatarPath: c.avatarPath,
        onCollapse: onCollapse,
        onSwipeUp: onCollapse,
        actions: [
          for (final b in buttons)
            PaButton(
              b.label,
              kind: b == buttons.first ? BtnKind.heroPrimary : BtnKind.heroSecondary,
              height: 36,
              padding: b == buttons.first ? 18 : 14,
              fg: b == buttons.first ? const Color(0xFF2F3AB8) : null,
              onTap: !canAct
                  ? null
                  : () {
                      if (settled?.call() ?? true) unawaited(c.pressButton(item.id, b.id));
                    },
            ),
        ],
        trailingAction: Pressable(
          onTap: () => showApprovalSheet(context, item.id),
          semanticLabel: '看全文',
          child: const SizedBox(
            height: 36,
            child: Center(
              child: Text('看全文 ›', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: Colors.white)),
            ),
          ),
        ),
      );
    });
  }
}

/// Offline: the waiting item drops to a dashed card (§3.2).
class OfflineApprovalCard extends StatelessWidget {
  const OfflineApprovalCard({super.key, required this.item});
  final ThreadItem item;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Pressable(
      onTap: () => showApprovalSheet(context, item.id),
      scale: .985,
      child: CustomPaint(
        painter: _DashedRRect(color: t.isDark ? t.amberBorder : Pa.amberDash, radius: 22),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: t.isDark ? t.card.withValues(alpha: .6) : const Color(0x99FFFFFF),
            borderRadius: Pa.r22,
          ),
          child: Row(
            children: [
              IconDisc(PaIcons.send, fg: t.amber, bg: t.amberSoft, iconSize: 16),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(item.approval.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: t.text2)),
                    const SizedBox(height: 1),
                    Text('重连后可处理', style: PaText.label.copyWith(color: t.amber)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashedRRect extends CustomPainter {
  _DashedRRect({required this.color, required this.radius});
  final Color color;
  final double radius;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)).deflate(.5));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 7) {
        canvas.drawPath(m.extractPath(d, d + 4), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedRRect old) => old.color != color;
}

// ---------------------------------------------------------------------------
// 审批详情

Future<void> showApprovalSheet(BuildContext context, String key) {
  final t = PaTokens.of(context);
  final trusted = t.skin == null ? null : buildTheme(brightness: t.brightness, accentIndex: t.accentIndex);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: trusted?.bottomSheetTheme.backgroundColor,
    builder: (_) {
      final detail = ApprovalSheet(itemKey: key);
      if (trusted == null) return detail;
      // A third-party texture or font must not obscure the approval or its choices.
      return Theme(
        data: trusted,
        child: DefaultTextStyle(style: trusted.textTheme.bodyMedium!, child: detail),
      );
    },
  );
}

class ApprovalSheet extends StatefulWidget {
  const ApprovalSheet({super.key, required this.itemKey});
  final String itemKey;
  @override
  State<ApprovalSheet> createState() => _ApprovalSheetState();
}

class _ApprovalSheetState extends State<ApprovalSheet> {
  Timer? _expiration;
  DateTime? _deadline;

  @override
  void dispose() {
    _expiration?.cancel();
    super.dispose();
  }

  void _refreshAtDeadline(DateTime? deadline) {
    if (_deadline == deadline) return;
    _deadline = deadline;
    _expiration?.cancel();
    final left = deadline?.difference(DateTime.now());
    if (left != null && left > Duration.zero) {
      _expiration = Timer(left, () {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final t = PaTokens.of(context);
    final item = c.store.item(widget.itemKey);
    if (item == null || item.type != ItemType.approval || item.data.isEmpty) {
      return SizedBox(height: 200, child: Center(child: Text('这件事已经不在了', style: TextStyle(color: t.muted))));
    }
    final a = item.approval;
    _refreshAtDeadline(_approvalDeadline(a));
    final done = !item.isPendingApproval;
    final answered = item.chosenButton != null;
    final expired = _expired(a);
    final canAct = !done && !answered && !expired && c.isOnline;
    final ordered = inlineButtons(a.buttons);
    final extra = a.buttons.where((b) => !ordered.contains(b)).toList();
    final parsed = ParsedApproval(a.body);

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .92,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: 8),
            Row(
              children: [
                IconDisc(PaIcons.send, fg: t.amber, bg: t.amberSoft, size: 48, iconSize: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.title.isEmpty ? '要你点头' : a.title, style: PaText.callTitle.copyWith(color: t.ink)),
                      const SizedBox(height: 2),
                      EveryMinute(
                        builder: (_) => Text(
                          _status(item, c.isOnline, answered, expired),
                          style: TextStyle(fontSize: 13, color: done ? t.muted : t.amber, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (parsed.fields.isNotEmpty) ...[
              PaCard(
                radius: 20,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (var i = 0; i < parsed.fields.length; i++)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        decoration: BoxDecoration(
                          border: i < parsed.fields.length - 1 ? Border(bottom: BorderSide(color: t.divider)) : null,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(width: 48, child: Text(parsed.fields[i].$1, style: PaText.body.copyWith(color: t.muted))),
                            Expanded(child: Text(parsed.fields[i].$2, style: PaText.body.copyWith(color: t.ink))),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
            ],
            Expanded(
              child: PaCard(
                radius: 20,
                padding: EdgeInsets.zero,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: _MailBody(parsed.text.isEmpty ? '（没有正文）' : parsed.text),
                ),
              ),
            ),
            if (parsed.reason != null) ...[
              const SizedBox(height: 14),
              _Reason(text: parsed.reason!, link: parsed.link, avatarPath: c.avatarPath),
            ],
            const SizedBox(height: 14),
            if (!done) ...[
              Row(
                children: [
                  if (ordered.length > 1) ...[
                    Expanded(
                      flex: 10,
                      child: PaButton(ordered[1].label,
                          height: 52,
                          fontSize: 16,
                          expand: true,
                          fg: ordered[1].style == ButtonTone.danger ? t.danger : null,
                          onTap: canAct ? () => _press(context, c, ordered[1].id) : null),
                    ),
                    const SizedBox(width: 10),
                  ],
                  if (ordered.isNotEmpty)
                    Expanded(
                      flex: 15,
                      child: PaButton(ordered.first.label,
                          kind: BtnKind.primary,
                          height: 52,
                          fontSize: 16,
                          expand: true,
                          shadow: canAct,
                          onTap: canAct ? () => _press(context, c, ordered.first.id) : null),
                    ),
                ],
              ),
              if (extra.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final b in extra)
                      PaButton(b.label, kind: BtnKind.quick, height: 40, onTap: canAct ? () => _press(context, c, b.id) : null),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  PaButton('跟她说要改哪里', kind: BtnKind.text, height: 40, icon: PaIcons.pencil, onTap: () {
                    Navigator.pop(context);
                    ComposerFocus.request(item.id, a.title);
                  }),
                  const SizedBox(width: 16),
                  PaButton('已经处理了', kind: BtnKind.text, height: 40, fg: t.muted, onTap: () async {
                    if (await confirmDismiss(context)) {
                      await c.dismissApproval(item.id);
                      if (context.mounted) Navigator.pop(context);
                    }
                  }),
                ],
              ),
            ] else
              PaButton('回到对话', height: 52, fontSize: 16, expand: true, onTap: () => Navigator.pop(context)),
          ],
        ),
      ),
    );
  }

  String _status(ThreadItem item, bool online, bool answered, bool expired) {
    if (!item.isPendingApproval) {
      return switch (item.approvalState) {
        ApprovalState.approved => '你同意了',
        ApprovalState.rejected => '你没同意',
        ApprovalState.handledElsewhere => '已在别处处理',
        ApprovalState.expired => '过期了',
        null => '你收起了',
      };
    }
    if (expired) return '过期了';
    if (answered) return '已回复 · 等她确认';
    return online ? waitLabel(item.approval, long: true) : '连上才能在这里处理';
  }

  Future<void> _press(BuildContext context, PaController c, String buttonId) async {
    final item = c.store.item(widget.itemKey);
    if (item == null || !item.isPendingApproval || _expired(item.approval)) return;
    await c.pressButton(widget.itemKey, buttonId);
    if (context.mounted) Navigator.pop(context);
  }
}

/// Mail text: 15/24 #2A2B36, "[占位]" highlighted for the user to check.
class _MailBody extends StatelessWidget {
  const _MailBody(this.text);
  final String text;

  static final _complex = RegExp(r'^\s*([-*+]|\d+\.|#|```|>)', multiLine: true);
  static final _token = RegExp(r'\*\*(.+?)\*\*|\[([^\]]+)\](?!\()');

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final base = TextStyle(fontSize: 15, height: 24 / 15, color: t.ink2);
    if (_complex.hasMatch(text)) return PaMarkdown(text, color: t.ink2, lineHeight: 24);
    final paras = text.split(RegExp(r'\n\s*\n'));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < paras.length; i++) ...[
          if (i > 0) const SizedBox(height: 10),
          Text.rich(TextSpan(style: base, children: _spans(paras[i].trim(), t))),
        ],
      ],
    );
  }

  List<InlineSpan> _spans(String s, PaTokens t) {
    final out = <InlineSpan>[];
    var at = 0;
    for (final m in _token.allMatches(s)) {
      if (m.start > at) out.add(TextSpan(text: s.substring(at, m.start)));
      if (m.group(1) != null) {
        out.add(TextSpan(text: m.group(1), style: const TextStyle(fontWeight: FontWeight.w600)));
      } else {
        out.add(TextSpan(
          text: ' [${m.group(2)}] ',
          style: TextStyle(background: Paint()..color = t.isDark ? t.amberSoft : Pa.highlight),
        ));
      }
      at = m.end;
    }
    if (at < s.length) out.add(TextSpan(text: s.substring(at)));
    return out;
  }
}

class _Reason extends StatelessWidget {
  const _Reason({required this.text, required this.link, required this.avatarPath});
  final String text;
  final Uri? link;
  final String? avatarPath;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final body = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: t.isDark ? t.accentSoft : const Color(0xFFEEEDF8),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        children: [
          AgentAvatar(path: avatarPath, size: 32),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('「$text」', style: TextStyle(fontSize: 14, height: 20 / 14, color: t.ink)),
                if (link != null) Text('看原邮件 ›', style: PaText.label.copyWith(color: t.muted)),
              ],
            ),
          ),
        ],
      ),
    );
    if (link == null) return body;
    return Pressable(
      scale: .985,
      onTap: () => launchUrl(link!, mode: LaunchMode.externalApplication),
      child: body,
    );
  }
}

/// Lets the approval sheet hand the composer a "reply about" context.
abstract final class ComposerFocus {
  static final ValueNotifier<(String key, String title)?> target = ValueNotifier(null);
  static void request(String key, String title) => target.value = (key, title);
}
