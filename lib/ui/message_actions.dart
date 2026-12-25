// Long-press on a message: copy it whole, or pick part of it.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'widgets/common.dart';

final _mdLink = RegExp(r'\[([^\]]+)\]\((\S+?)\)');

/// Text as it reads in the bubble. Links keep their address, code stays as is.
String copyableText(String source) {
  final parts = source.split('```');
  for (var i = 0; i < parts.length; i += 2) {
    parts[i] = parts[i]
        .replaceAllMapped(_mdLink, (m) => m[1] == m[2] ? m[1]! : '${m[1]} ${m[2]}')
        .replaceAllMapped(RegExp(r'\*\*(.+?)\*\*'), (m) => m[1]!)
        .replaceAllMapped(RegExp(r'`([^`\n]+)`'), (m) => m[1]!)
        .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '');
  }
  for (var i = 1; i < parts.length; i += 2) {
    // Drop the language tag after the opening fence.
    parts[i] = parts[i].replaceFirst(RegExp(r'^[\w+-]*\n'), '');
  }
  return parts.join().trim();
}

Future<void> showMessageActions(BuildContext context, String source) async {
  final text = copyableText(source);
  if (text.isEmpty) return;
  unawaited(HapticFeedback.selectionClick());
  final messenger = ScaffoldMessenger.of(context);
  final choice = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const SheetHandle(),
          const SizedBox(height: 8),
          RowGroup(children: [
            PaRow(title: '复制', disc: (PaIcons.note, Disc.indigo), chevron: false, onTap: () => Navigator.pop(ctx, 'copy')),
            PaRow(title: '选择文字', disc: (PaIcons.pencil, Disc.grey), onTap: () => Navigator.pop(ctx, 'select')),
          ]),
        ]),
      ),
    ),
  );
  if (choice == 'copy') {
    await Clipboard.setData(ClipboardData(text: text));
    showHint(messenger, '已复制');
  } else if (choice == 'select' && context.mounted) {
    await _showSelectable(context, text);
  }
}

Future<void> _showSelectable(BuildContext context, String text) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .85),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SheetHandle(),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
              child: SelectableText(text, style: PaText.body.copyWith(color: PaTokens.of(ctx).ink, height: 1.6)),
            ),
          ),
        ]),
      ),
    );

/// Long-press target around a bubble.
class MessagePress extends StatelessWidget {
  const MessagePress({super.key, required this.text, required this.child});
  final String text;
  final Widget child;
  @override
  Widget build(BuildContext context) => text.trim().isEmpty
      ? child
      : GestureDetector(onLongPress: () => showMessageActions(context, text), child: child);
}
