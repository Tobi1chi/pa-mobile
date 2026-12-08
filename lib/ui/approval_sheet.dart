// Pinned approval cards (NewHome) and the approval detail sheet (NewApproval).

import 'package:material_ui/material_ui.dart';

import '../protocol/frames.dart';
import '../state/pa_controller.dart';
import '../store/thread_store.dart';
import 'app.dart';
import 'format.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/messages.dart';

/// "等你 · 28 分钟内" or "等你".
String waitLabel(ApprovalFrame a, {bool long = false}) {
  final exp = a.expiresAt == null ? null : DateTime.tryParse(a.expiresAt!);
  if (exp == null) return '等你';
  final left = remaining(exp.toLocal(), DateTime.now());
  if (left == null) return '等你 · 到期了';
  return long ? '等你 · 还剩 $left' : '等你 · $left内';
}

/// Inline buttons on the pinned card: the primary one last (like 不同意 / 同意),
/// at most two; the rest are in the sheet.
List<FrameButton> inlineButtons(List<FrameButton> all) {
  if (all.length <= 2) {
    final l = [...all];
    l.sort((a, b) => (a.style == ButtonTone.primary ? 1 : 0).compareTo(b.style == ButtonTone.primary ? 1 : 0));
    return l;
  }
  final primary = all.where((b) => b.style == ButtonTone.primary).firstOrNull ?? all.first;
  final other = all.firstWhere((b) => b != primary);
  return [other, primary];
}

Future<bool> confirmDismiss(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Pa.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Text('收起这件事？', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        content: const Text('已经在别处处理过的话就收起。只是这台手机上不再钉着，不会告诉她你的决定。',
            style: TextStyle(fontSize: 14, color: Pa.muted, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('不收', style: TextStyle(color: Pa.muted))),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('收起', style: TextStyle(color: Pa.ink))),
        ],
      ),
    ) ??
    false;

class PinnedApproval extends StatelessWidget {
  const PinnedApproval({super.key, required this.item, required this.offline});
  final ThreadItem item;
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    final a = item.approval;
    if (offline) return _OfflineCard(a: a, onTap: () => showApprovalSheet(context, item.id));
    final answered = item.chosenButton != null;
    return Dismissible(
      key: ValueKey('pin-${item.id}'),
      direction: DismissDirection.horizontal,
      confirmDismiss: (_) => confirmDismiss(context),
      onDismissed: (_) => c.dismissApproval(item.id),
      child: Container(
        margin: const EdgeInsets.only(top: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Pa.card,
          borderRadius: Pa.r22,
          border: Border.all(color: Pa.amberBorder),
          boxShadow: Pa.pinShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => showApprovalSheet(context, item.id),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: const BoxDecoration(color: Pa.amberSoft, shape: BoxShape.circle),
                    child: const Icon(Icons.send_outlined, size: 18, color: Pa.amber),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(answered ? '已回复 · 等她确认' : waitLabel(a),
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Pa.amber)),
                        const SizedBox(height: 1),
                        Text(a.title.isEmpty ? '有件事要你拍板' : a.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, height: 21 / 15, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Pill(label: '看全文', onTap: () => showApprovalSheet(context, item.id)),
                for (final b in inlineButtons(a.buttons)) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    flex: b.style == ButtonTone.primary ? 13 : 10,
                    child: Pill(
                      label: b.label,
                      expand: true,
                      danger: b.style == ButtonTone.danger,
                      kind: b.style == ButtonTone.primary ? PillKind.dark : PillKind.light,
                      onTap: answered ? null : () => c.pressButton(item.id, b.id),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OfflineCard extends StatelessWidget {
  const _OfflineCard({required this.a, required this.onTap});
  final ApprovalFrame a;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(top: 10),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0x99FFFFFF),
            borderRadius: Pa.r20,
            border: Border.all(color: Pa.amberDash),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(color: Pa.amberMutedSoft, shape: BoxShape.circle),
                child: const Icon(Icons.send_outlined, size: 16, color: Pa.amberMuted),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, color: Pa.muted)),
                    const Text('连上才能在这里处理，备选通道里也能同意',
                        style: TextStyle(fontSize: 12, color: Pa.amberMuted)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}

/// Collapses many pinned approvals: first one in full, then "还有 N 件等你".
class PinnedApprovals extends StatefulWidget {
  const PinnedApprovals({super.key, required this.items, required this.offline});
  final List<ThreadItem> items;
  final bool offline;
  @override
  State<PinnedApprovals> createState() => _PinnedApprovalsState();
}

class _PinnedApprovalsState extends State<PinnedApprovals> {
  bool _expanded = false;
  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    final shown = _expanded ? items : items.take(1).toList();
    final list = Column(
      children: [
        for (final it in shown) PinnedApproval(key: ValueKey(it.id), item: it, offline: widget.offline),
        if (items.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Pill(
              label: _expanded ? '收起' : '还有 ${items.length - 1} 件等你',
              height: 32,
              fontSize: 13,
              kind: PillKind.outline,
              onTap: () => setState(() => _expanded = !_expanded),
            ),
          ),
      ],
    );
    if (!_expanded) return list;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .45),
      child: SingleChildScrollView(child: list),
    );
  }
}

Future<void> showApprovalSheet(BuildContext context, String key) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ApprovalSheet(itemKey: key),
    );

class ApprovalSheet extends StatelessWidget {
  const ApprovalSheet({super.key, required this.itemKey});
  final String itemKey;

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final item = c.store.item(itemKey);
    if (item == null || item.type != ItemType.approval || item.data.isEmpty) {
      return const SizedBox(height: 200, child: Center(child: Text('这件事已经不在了', style: TextStyle(color: Pa.muted))));
    }
    final a = item.approval;
    final done = !item.isPendingApproval;
    final answered = item.chosenButton != null;
    final canAct = !done && !answered && c.isOnline;
    final ordered = inlineButtons(a.buttons);
    final extra = a.buttons.where((b) => !ordered.contains(b)).toList();
    final status = done
        ? switch (item.approvalState) {
            ApprovalState.approved => '你同意了',
            ApprovalState.rejected => '你没同意',
            ApprovalState.handledElsewhere => '已在别处处理',
            ApprovalState.expired => '过期了',
            null => '你收起了',
          }
        : answered
            ? '已回复 · 等她确认'
            : (c.isOnline ? waitLabel(a, long: true) : '连上才能在这里处理');

    return SizedBox(
      height: MediaQuery.sizeOf(context).height * .92,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHandle(),
            const SizedBox(height: 4),
            Row(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: const BoxDecoration(color: Pa.amberSoft, shape: BoxShape.circle),
                  child: const Icon(Icons.send_outlined, size: 22, color: Pa.amber),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(a.title.isEmpty ? '要你拍板' : a.title,
                          style: const TextStyle(fontSize: 22, height: 28 / 22, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(status, style: const TextStyle(fontSize: 13, color: Pa.amber, fontWeight: FontWeight.w500)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Expanded(
              child: PaCard(
                radius: 20,
                padding: EdgeInsets.zero,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: PaMarkdown(a.body.isEmpty ? '（没有正文）' : a.body, color: Pa.ink2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (!done) ...[
              Row(
                children: [
                  for (final b in ordered) ...[
                    if (b != ordered.first) const SizedBox(width: 10),
                    Expanded(
                      flex: b.style == ButtonTone.primary ? 15 : 10,
                      child: Pill(
                        label: b.label,
                        height: 52,
                        fontSize: 16,
                        expand: true,
                        danger: b.style == ButtonTone.danger,
                        kind: b.style == ButtonTone.primary ? PillKind.dark : PillKind.light,
                        onTap: canAct ? () => _press(context, c, b.id) : null,
                      ),
                    ),
                  ],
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
                      Pill(label: b.label, kind: PillKind.outline, onTap: canAct ? () => _press(context, c, b.id) : null),
                  ],
                ),
              ],
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      _replyAbout(context, item);
                    },
                    icon: const Icon(Icons.edit_outlined, size: 16, color: Pa.indigo),
                    label: const Text('跟她说要改哪里', style: TextStyle(color: Pa.indigo, fontWeight: FontWeight.w500)),
                  ),
                  TextButton(
                    onPressed: () async {
                      if (await confirmDismiss(context)) {
                        await c.dismissApproval(item.id);
                        if (context.mounted) Navigator.pop(context);
                      }
                    },
                    child: const Text('已在别处处理', style: TextStyle(color: Pa.muted)),
                  ),
                ],
              ),
            ] else
              Pill(label: '回到对话', height: 52, fontSize: 16, expand: true, onTap: () => Navigator.pop(context)),
          ],
        ),
      ),
    );
  }

  Future<void> _press(BuildContext context, PaController c, String buttonId) async {
    await c.pressButton(itemKey, buttonId);
    if (context.mounted) Navigator.pop(context);
  }

  void _replyAbout(BuildContext context, ThreadItem item) => ComposerFocus.request(item.id, item.approval.title);
}

/// Lets the approval sheet hand the composer a "reply about" context.
abstract final class ComposerFocus {
  static final ValueNotifier<(String key, String title)?> target = ValueNotifier(null);
  static void request(String key, String title) => target.value = (key, title);
}
