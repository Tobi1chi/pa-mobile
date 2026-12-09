// Tier-4 incoming call screen.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../notify/tier_policy.dart';
import '../protocol/frames.dart';
import '../store/thread_store.dart';
import 'app.dart';
import 'theme.dart';
import 'widgets/common.dart';
import 'widgets/messages.dart';

class CallScreen extends StatefulWidget {
  const CallScreen({super.key, required this.itemKey});
  final String itemKey;
  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> with SingleTickerProviderStateMixin {
  bool _answering = false;
  late final AnimationController _ring = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))
    ..repeat();

  @override
  void initState() {
    super.initState();
    HapticFeedback.heavyImpact();
  }

  @override
  void dispose() {
    _ring.dispose();
    super.dispose();
  }

  Future<void> _later(ThreadItem item) async {
    final c = PaScope.read(context);
    if (item.deliver.callExpiresAt != null) {
      if (_answering) return;
      try {
        await c.respondToCall(widget.itemKey, answer: false);
      } catch (_) {
        await c.notifier.cancel(widget.itemKey);
      }
      if (mounted) Navigator.pop(context);
      return;
    }
    // Becomes a tier-3 notification (and stays in the thread).
    await c.notifier.show(item, NotifyForm.ring, agentName: c.agentName, avatarPath: c.avatarPath);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _answer() async {
    final c = PaScope.read(context);
    if (c.store.item(widget.itemKey)?.deliver.callExpiresAt != null) {
      if (_answering) return;
      setState(() => _answering = true);
      try {
        final url = await c.respondToCall(widget.itemKey, answer: true);
        if (url == null || !await launchUrl(url, mode: LaunchMode.externalApplication)) {
          throw StateError('call URL unavailable');
        }
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('来电已结束或暂时无法接通')));
        setState(() => _answering = false);
        return;
      }
      if (mounted) Navigator.pop(context);
      return;
    }
    await c.notifier.cancel(widget.itemKey);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final item = c.store.item(widget.itemKey);
    if (item == null || item.type != ItemType.deliver) {
      return const Scaffold(backgroundColor: Color(0xFF140C12));
    }
    final d = item.deliver;
    final text = plainText(d.text);
    final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();
    final title = lines.isEmpty ? '有急事找你' : lines.first;
    final rest = lines.skip(1).join('\n');
    final chosen = item.chosenButton;

    return Scaffold(
      backgroundColor: const Color(0xFF140C12),
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(0, -.6),
            radius: 1.2,
            colors: [Color(0xFF4A1E24), Color(0xFF22121A), Color(0xFF140C12)],
            stops: [0, .55, 1],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 40),
            child: Column(
              children: [
                Container(
                  height: 30,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: const Color(0x2EFF5C48),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: const Color(0x66FF7864)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFFFF5C48), shape: BoxShape.circle)),
                    const SizedBox(width: 8),
                    Text(d.callExpiresAt == null ? '急事 · ${c.agentName}来电' : '${c.agentName}来电',
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Color(0xFFFFB4A8))),
                  ]),
                ),
                const SizedBox(height: 48),
                SizedBox(
                  width: 132,
                  height: 132,
                  child: AnimatedBuilder(
                    animation: _ring,
                    builder: (_, child) => Stack(
                      clipBehavior: Clip.none,
                      children: [
                        for (final phase in [0.0, .5])
                          Positioned.fill(
                            child: Transform.scale(
                              scale: .8 + (((_ring.value + phase) % 1) * 1.1),
                              child: Opacity(
                                opacity: (.7 * (1 - ((_ring.value + phase) % 1))).clamp(0, 1),
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(40),
                                    border: Border.all(color: const Color(0xB3FF5C48), width: 2),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        child!,
                      ],
                    ),
                    child: AgentAvatar(path: c.avatarPath, size: 132, radius: 40),
                  ),
                ),
                const SizedBox(height: 32),
                Text(title,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 30, height: 38 / 30, fontWeight: FontWeight.w600, color: Colors.white)),
                if (d.buttons.isNotEmpty || rest.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0x14FFFFFF),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: const Color(0x1AFFFFFF)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('接之前先看一眼', style: TextStyle(fontSize: 13, color: Color(0x99FFFFFF))),
                        if (rest.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 140),
                            child: SingleChildScrollView(
                              child: PaMarkdown(rest, color: Colors.white),
                            ),
                          ),
                        ],
                        if (d.buttons.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Row(children: [
                            for (final b in d.buttons.take(3)) ...[
                              if (b != d.buttons.first) const SizedBox(width: 8),
                              Expanded(child: _Option(button: b, chosen: chosen, onTap: () => c.pressButton(d.key, b.id))),
                            ],
                          ]),
                        ],
                      ],
                    ),
                  ),
                ],
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _RoundAction(
                      color: const Color(0x24FFFFFF),
                      icon: Icons.call_end_rounded,
                      label: d.callExpiresAt == null ? '稍后' : '拒接',
                      sub: '转成通知',
                      onTap: () => _later(item),
                    ),
                    _RoundAction(
                      color: Pa.green,
                      icon: Icons.call_rounded,
                      label: '接听',
                      sub: '去对话里看',
                      onTap: _answer,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Option extends StatelessWidget {
  const _Option({required this.button, required this.chosen, required this.onTap});
  final FrameButton button;
  final String? chosen;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final picked = chosen == button.id;
    return Opacity(
      opacity: chosen != null && !picked ? .45 : 1,
      child: Material(
        color: picked ? const Color(0x3334C759) : const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: chosen == null ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              if (picked) ...[const Icon(Icons.check_rounded, size: 16, color: Colors.white), const SizedBox(width: 4)],
              Flexible(
                child: Text(button.label,
                    maxLines: 2,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Colors.white)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

class _RoundAction extends StatelessWidget {
  const _RoundAction({required this.color, required this.icon, required this.label, required this.sub, required this.onTap});
  final Color color;
  final IconData icon;
  final String label;
  final String sub;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Column(
        children: [
          Semantics(
            button: true,
            label: label,
            child: Material(
              color: color,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: onTap,
                child: SizedBox(width: 72, height: 72, child: Icon(icon, size: 28, color: Colors.white)),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Text(label, style: const TextStyle(fontSize: 14, color: Colors.white)),
          Text(sub, style: const TextStyle(fontSize: 12, color: Color(0x8CFFFFFF))),
        ],
      );
}
