// First meeting (NewMeet): shown once, right after the first pairing.
// Big two-line greeting, her two bubbles, then the three permissions she
// needs to reach you. "好，开始吧" drops into the thread.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'menu_sheet.dart' show hostLabel;
import 'theme.dart';
import 'widgets/common.dart';

/// Meta key set once the first-meeting page has been dismissed.
const metMetaKey = 'ui.met';

class MeetScreen extends StatefulWidget {
  const MeetScreen({super.key});
  @override
  State<MeetScreen> createState() => _MeetScreenState();
}

class _MeetScreenState extends State<MeetScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // Bubbles fade in at .5 s and 1 s; one controller drives both.
  late final _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..forward();
  late final _bob = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat(reverse: true);
  bool? _notify;
  bool? _fullScreen;
  bool? _battery;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final c = PaScope.read(context);
    final notify = await c.notifier.enabled();
    final fullScreen = await c.androidSync?.fullScreenAllowed() ?? true;
    final battery = await c.androidSync?.batteryExempt();
    if (mounted) {
      setState(() {
        _notify = notify;
        _fullScreen = fullScreen;
        _battery = battery;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _intro.dispose();
    _bob.dispose();
    super.dispose();
  }

  Animation<double> _fade(double from) => CurvedAnimation(
    parent: _intro,
    curve: Interval(from, (from + .4 / 1.4).clamp(0, 1), curve: Curves.easeOut),
  );

  @override
  Widget build(BuildContext context) {
    final c = PaScope.of(context);
    final t = PaTokens.of(context);
    final name = c.agentName;
    final bubbles = ['以后邮件、日历和消息我帮你盯着，要你拍板的才来找你。', '想你的时候，我也会打给你。不接也没关系。'];
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: t.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: t.isDark ? t.pageGradient : Pa.pairGradient,
          ),
          child: Stack(
            children: [
              if (!t.isDark) ...const [
                Positioned(
                  left: -80,
                  top: -120,
                  width: 320,
                  height: 320,
                  child: _Glow(Color(0x73A096FF)),
                ),
                Positioned(
                  right: -110,
                  top: 60,
                  width: 300,
                  height: 300,
                  child: _Glow(Color(0x73FFCDB4)),
                ),
              ],
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Center(
                                child: Container(
                                  height: 28,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: t.card.withValues(alpha: .75),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const PaIcon(
                                        PaIcons.check,
                                        size: 14,
                                        color: Color(0xFF1B7A43),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        '已连上${hostLabel(c)}',
                                        style: const TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: Color(0xFF1B7A43),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 24),
                              Padding(
                                padding: const EdgeInsets.only(left: 4),
                                child: RepaintBoundary(
                                  child: AnimatedBuilder(
                                    animation: _bob,
                                    builder: (_, child) => Transform.translate(
                                      offset: Offset(
                                        0,
                                        -4 *
                                            Curves.easeInOut.transform(
                                              _bob.value,
                                            ),
                                      ),
                                      child: child,
                                    ),
                                    child: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(22),
                                        boxShadow: const [
                                          BoxShadow(
                                            color: Colors.white,
                                            spreadRadius: 4,
                                          ),
                                          BoxShadow(
                                            color: Color(0x40463CA0),
                                            blurRadius: 36,
                                            offset: Offset(0, 16),
                                          ),
                                        ],
                                      ),
                                      child: AgentAvatar(
                                        path: c.avatarPath,
                                        size: 72,
                                        radius: 22,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 18),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                child: Text.rich(
                                  TextSpan(
                                    children: [
                                      TextSpan(text: '你好，我是$name\n'),
                                      const TextSpan(
                                        text: '很高兴见到你',
                                        style: TextStyle(
                                          color: Color(0xFF7E7BA3),
                                        ),
                                      ),
                                    ],
                                  ),
                                  style: TextStyle(
                                    fontSize: 30,
                                    height: 38 / 30,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -.4,
                                    color: t.ink,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 16),
                              for (final (i, text) in bubbles.indexed) ...[
                                if (i > 0) const SizedBox(height: 8),
                                FadeTransition(
                                  opacity: _fade(i == 0 ? .5 / 1.4 : 1 / 1.4),
                                  child: _Bubble(text),
                                ),
                              ],
                              const SizedBox(height: 22),
                              RowGroup(
                                children: [
                                  PaRow(
                                    title: '让我能叫你',
                                    subtitle: '通知权限',
                                    disc: (PaIcons.bell, Disc.purple),
                                    minHeight: 60,
                                    trailing: _notify == true
                                        ? const ReceiptPill(
                                            '已允许',
                                            positive: true,
                                          )
                                        : PaButton(
                                            '允许',
                                            kind: BtnKind.primary,
                                            height: 32,
                                            fontSize: 13,
                                            onTap: () async {
                                              await c
                                                  .requestNotificationPermission();
                                              await _refresh();
                                            },
                                          ),
                                  ),
                                  if (c.androidSync != null) ...[
                                    PaRow(
                                      title: '让我能打给你',
                                      subtitle: '全屏来电权限 · Android',
                                      disc: (PaIcons.phone, Disc.red),
                                      minHeight: 60,
                                      trailing: _fullScreen == true
                                          ? const ReceiptPill(
                                              '已允许',
                                              positive: true,
                                            )
                                          : PaButton(
                                              '允许',
                                              kind: BtnKind.primary,
                                              height: 32,
                                              fontSize: 13,
                                              onTap: c
                                                  .requestFullScreenPermission,
                                            ),
                                    ),
                                    PaRow(
                                      title: '别让系统把我关掉',
                                      subtitle: '关掉电池优化，保持后台连接',
                                      disc: (PaIcons.battery, Disc.green),
                                      minHeight: 60,
                                      trailing: _battery == true
                                          ? const ReceiptPill(
                                              '已允许',
                                              positive: true,
                                            )
                                          : PaButton(
                                              '去设置',
                                              height: 32,
                                              fontSize: 13,
                                              onTap: c
                                                  .androidSync!
                                                  .openBatterySettings,
                                            ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      PaButton(
                        '好，开始吧',
                        kind: BtnKind.primary,
                        height: 54,
                        fontSize: 16,
                        expand: true,
                        shadow: true,
                        onTap: () => c.setUiPreference('met', '1'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble(this.text);
  final String text;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: t.card,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(6),
            topRight: Radius.circular(22),
            bottomLeft: Radius.circular(22),
            bottomRight: Radius.circular(22),
          ),
          boxShadow: t.cardShadow,
        ),
        child: Text(
          text,
          style: TextStyle(fontSize: 15, height: 23 / 15, color: t.ink),
        ),
      ),
    );
  }
}

class _Glow extends StatelessWidget {
  const _Glow(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(
        radius: .7071,
        colors: [color, color.withValues(alpha: 0)],
        stops: const [0, .7],
      ),
    ),
  );
}
