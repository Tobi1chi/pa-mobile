// 首屏 — the one thread with her (NewHome §3.1, NewOffline §3.2, NewMissed §3.3).
//
// Layout: header (board · what she's doing · avatar) → two-line greeting →
// floating hero card whose bottom edge overlaps the thread by 40px → thread
// (bottom-anchored, top 56px faded under the card) → composer card.
//
// Performance: the screen rebuilds only on the handful of values each part
// selects; thread rows are derived once per store revision and built lazily.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart' show LongPressGestureRecognizer, TapGestureRecognizer;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../media/voice_note.dart';
import '../net/connection.dart';
import '../state/host_settings.dart';
import '../state/pa_controller.dart';
import '../store/thread_store.dart';
import '../util/mime.dart';
import 'app.dart';
import 'approval_sheet.dart';
import 'capture_screen.dart';
import 'dashboard_screen.dart';
import 'format.dart';
import 'menu_sheet.dart';
import 'pa_selectors.dart';
import 'quick_settings.dart';
import 'share_sheet.dart';
import 'theme.dart';
import 'ticker.dart';
import 'widgets/common.dart';
import 'widgets/hero.dart';
import 'widgets/messages.dart';
import 'widgets/voice_take.dart';

// ---------------------------------------------------------------------------
// Derived state (memoised per store revision)

/// A 想你来电 that rang out unanswered (§3.3).
class MissedCall {
  const MissedCall(this.key, this.at);
  final String key;
  final DateTime at;
}

class _Derived {
  static ThreadStore? _store;
  static int _rev = -1;
  static DateTime _day = DateTime(0);
  static List<RowSpec> _rows = const [];
  static MissedCall? _missed;
  static String? _missedDismissed;

  static void _refresh(PaController c) {
    final now = DateTime.now();
    final day = DateTime(now.year, now.month, now.day);
    final dismissed = c.store.meta('ui.missed-dismissed');
    if (identical(c.store, _store) && c.store.revision == _rev && day == _day && dismissed == _missedDismissed) return;
    _store = c.store;
    _rev = c.store.revision;
    _day = day;
    _missedDismissed = dismissed;
    final items = c.threadItems;
    _rows = buildRowSpecs(c.store, items, now);
    _missed = null;
    for (var i = items.length - 1, seen = 0; i >= 0 && seen < 40; i--, seen++) {
      final it = items[i];
      if (it.type == ItemType.outgoing) break; // she already heard back
      if (it.type != ItemType.deliver) continue;
      final d = it.deliver;
      final exp = DateTime.tryParse(d.callExpiresAt ?? '');
      if (exp == null) continue;
      if (d.callTone == 'urgent') break;
      final at = it.time ?? exp.toLocal();
      if (now.isAfter(exp) &&
          now.difference(at) < const Duration(hours: 12) &&
          c.store.meta('call.handled.${it.id}') != 'answered' &&
          dismissed != it.id) {
        _missed = MissedCall(it.id, at);
      }
      break;
    }
  }

  static List<RowSpec> rows(PaController c) {
    _refresh(c);
    return _rows;
  }

  static MissedCall? missed(PaController c) {
    _refresh(c);
    return _missed;
  }
}

enum _Mode { normal, offline, missed }

// ---------------------------------------------------------------------------

class ThreadScreen extends StatefulWidget {
  const ThreadScreen({super.key});
  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  bool? _notifOk;

  /// Approval key whose hero the user swiped away (collapsed to the pill).
  final _collapsed = ValueNotifier<String?>(null);

  /// The permission can change in system settings while the app is away.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _checkNotif);
    _checkNotif();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _collapsed.dispose();
    super.dispose();
  }

  Future<void> _checkNotif() async {
    final ok = await PaScope.read(context).notifier.enabled();
    if (mounted) setState(() => _notifOk = ok);
  }

  @override
  Widget build(BuildContext context) {
    return PaSelector<_Mode>(
      selector: (c) => c.isOffline ? _Mode.offline : (_Derived.missed(c) != null ? _Mode.missed : _Mode.normal),
      builder: (context, mode, _) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          resizeToAvoidBottomInset: true,
          body: PaBackdrop(
            page: 'home',
            variant: switch (mode) {
              _Mode.offline => Backdrop.offline,
              _Mode.missed => Backdrop.missed,
              _Mode.normal => Backdrop.primary,
            },
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: LayoutBuilder(builder: (context, box) {
                  final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
                  final compact = keyboard || box.maxHeight < 690 || box.maxWidth < 320 ||
                      MediaQuery.textScalerOf(context).scale(16) > 19;
                  return Column(
                    children: [
                      _Header(collapsed: _collapsed, compact: compact),
                      if (!compact) ...[
                        const SizedBox(height: 20),
                        _Greeting(mode: mode),
                      ],
                      if (!compact && _notifOk == false && mode != _Mode.offline)
                        _PermissionRow(onAllow: () async {
                          await PaScope.read(context).requestNotificationPermission();
                          await _checkNotif();
                        }),
                      Expanded(child: _Stage(mode: mode, collapsed: _collapsed, compact: compact)),
                      Composer(maxLines: box.maxHeight < 325 ? 1 : box.maxHeight < 470 ? 3 : 5),
                    ],
                  );
                }),
              ),
            ),
          ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Header: board · status pill · avatar

class _Header extends StatelessWidget {
  const _Header({required this.collapsed, required this.compact});
  final bool compact;
  final ValueNotifier<String?> collapsed;

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return SizedBox(
      height: 48,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            RoundButton(
              icon: PaIcons.grid,
              label: '看板',
              bg: t.isDark ? t.card : const Color(0xD9FFFFFF),
              shadow: t.isDark ? null : Pa.headerButtonShadow,
              onTap: () => openDashboard(context, DashboardPage.board),
            ),
            const SizedBox(width: 8),
            Expanded(child: Center(child: _StatusPill(collapsed: collapsed, compact: compact))),
            const SizedBox(width: 8),
            const _HeaderAvatar(),
          ],
        ),
      ),
    );
  }
}

class _HeaderAvatar extends StatelessWidget {
  const _HeaderAvatar();
  @override
  Widget build(BuildContext context) {
    return PaSelector<(String?, bool, bool)>(
      selector: (c) => (c.avatarPath, c.isOnline, c.isOffline),
      builder: (context, s, _) {
        final t = PaTokens.of(context);
        return Pressable(
          onTap: () => showMenuSheet(context),
          semanticLabel: '${PaScope.read(context).agentName}：看板、事件和设置',
          child: SizedBox(
            width: 44,
            height: 44,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                AgentAvatar(path: s.$1, grey: s.$3, ring: 2),
                if (s.$2 || s.$3)
                  Positioned(
                    right: -1,
                    bottom: -1,
                    child: _OnlineDot(online: s.$2, border: t.isDark ? t.bg : Colors.white),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 12px dot with a soft pulse while online (nhPulse, 2.2s).
class _OnlineDot extends StatefulWidget {
  const _OnlineDot({required this.online, required this.border});
  final bool online;
  final Color border;
  @override
  State<_OnlineDot> createState() => _OnlineDotState();
}

class _OnlineDotState extends State<_OnlineDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_OnlineDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.online && !MediaQuery.disableAnimationsOf(context)) {
      if (!_c.isAnimating) _c.repeat();
    } else {
      _c.stop();
      _c.value = 1;
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.online ? Pa.green : Pa.offlineGrey;
    return RepaintBoundary(
      child: CustomPaint(
        size: const Size.square(12),
        painter: _PulsePainter(_c, color, widget.border),
      ),
    );
  }
}

class _PulsePainter extends CustomPainter {
  _PulsePainter(this.anim, this.color, this.border) : super(repaint: anim);
  final Animation<double> anim;
  final Color color;
  final Color border;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final v = anim.value;
    if (v < .7) {
      final p = v / .7;
      canvas.drawCircle(center, 6 + 6 * p, Paint()..color = color.withValues(alpha: .45 * (1 - p)));
    }
    canvas.drawCircle(center, 6, Paint()..color = border);
    canvas.drawCircle(center, 4, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_PulsePainter old) => old.color != color || old.border != border;
}

/// Center of the header: what she's doing, or the collapsed waiting pill.
class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.collapsed, required this.compact});
  final bool compact;
  final ValueNotifier<String?> collapsed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: collapsed,
      builder: (context, collapsedKey, _) => PaSelector<_StatusState>(
        selector: (c) => _StatusState.of(c, collapsedKey, compact: compact),
        builder: (context, s, _) {
          final Widget pill = s.waitingKey != null
              ? _WaitingPill(s: s, collapsed: collapsed, compact: compact)
              : _ActivityPill(s: s);
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 350),
            switchInCurve: const Cubic(.2, .8, .2, 1),
            transitionBuilder: (child, a) => FadeTransition(
              opacity: a,
              child: SlideTransition(position: Tween(begin: const Offset(0, -.3), end: Offset.zero).animate(a), child: child),
            ),
            child: KeyedSubtree(key: ValueKey(s.waitingKey != null), child: pill),
          );
        },
      ),
    );
  }
}

@immutable
class _StatusState {
  const _StatusState({
    required this.text,
    this.dots = false,
    this.dot,
    this.waitingKey,
    this.waitingCount = 0,
    this.stoppable = false,
  });
  final String text;
  final bool dots;

  /// She is busy and can be interrupted from here.
  final bool stoppable;
  final Color? dot;
  final String? waitingKey;
  final int waitingCount;

  static _StatusState of(PaController c, String? collapsedKey, {bool compact = false}) {
    final pending = c.pendingApprovals;
    if (compact && pending.isNotEmpty) {
      return _StatusState(text: '', waitingKey: pending.first.id, waitingCount: pending.length);
    }
    if (!c.isOffline && collapsedKey != null && pending.isNotEmpty && pending.first.id == collapsedKey) {
      return _StatusState(text: '', waitingKey: collapsedKey, waitingCount: pending.length);
    }
    if (c.connState.phase == ConnPhase.stopped) {
      return _StatusState(
        dot: Pa.offlineGrey,
        text: switch (c.connState.stopReason) {
          StopReason.replaced => '在别处连上了',
          StopReason.version => '需要更新 App',
          _ => '连不上',
        },
      );
    }
    if (c.isOffline) {
      final since = c.offlineSince;
      final where = hostLabel(c);
      return _StatusState(
        dot: Pa.offlineGrey,
        text: since == null ? '连不上$where' : '连不上$where · ${duration(DateTime.now().difference(since))}',
      );
    }
    if (!c.isOnline) return const _StatusState(text: '正在连接…', dots: true);
    if (c.stopping) return const _StatusState(text: '正在停下…', dots: true);
    if (c.typing) return _StatusState(text: '正在输入…', dots: true, stoppable: c.canStop);
    if (c.activity != null) return _StatusState(text: c.activity!, dots: true, stoppable: c.canStop);
    return const _StatusState(text: '在线', dot: Pa.green);
  }

  @override
  bool operator ==(Object other) =>
      other is _StatusState &&
      other.text == text &&
      other.dots == dots &&
      other.dot == dot &&
      other.waitingKey == waitingKey &&
      other.waitingCount == waitingCount &&
      other.stoppable == stoppable;

  @override
  int get hashCode => Object.hash(text, dots, dot, waitingKey, waitingCount, stoppable);
}

class _ActivityPill extends StatelessWidget {
  const _ActivityPill({required this.s});
  final _StatusState s;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final pill = Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: t.isDark ? t.card.withValues(alpha: .7) : const Color(0xB3FFFFFF),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (s.dots) ...[TypingDots(color: t.brand), const SizedBox(width: 8)],
          if (s.dot != null) ...[
            Container(width: 7, height: 7, decoration: BoxDecoration(color: s.dot, shape: BoxShape.circle)),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: EveryMinute(
              builder: (context) => Text(
                // Offline duration ticks with the clock.
                s.text.contains(' · ') && s.dot == Pa.offlineGrey
                    ? _StatusState.of(PaScope.read(context), null).text
                    : s.text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: t.text2),
              ),
            ),
          ),
        ],
      ),
    );
    final status = Semantics(liveRegion: true, child: pill);
    if (!s.stoppable) return status;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Flexible(child: status),
      Pressable(
        key: const ValueKey('stop'),
        semanticLabel: '停下她正在做的事',
        largeTarget: true,
        onTap: () => stopHer(context),
        child: ExcludeSemantics(
          child: Container(
            height: 32,
            margin: const EdgeInsets.only(left: 6),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(color: t.ink, borderRadius: BorderRadius.circular(16)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 9, height: 9, decoration: BoxDecoration(color: t.onInk, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 6),
              Text('停下', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.onInk)),
            ]),
          ),
        ),
      ),
    ]);
  }
}

class _WaitingPill extends StatelessWidget {
  const _WaitingPill({required this.s, required this.collapsed, required this.compact});
  final bool compact;
  final _StatusState s;
  final ValueNotifier<String?> collapsed;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final c = PaScope.read(context);
    final item = c.store.item(s.waitingKey!);
    return Pressable(
      onTap: () {
        if (compact) {
          FocusManager.instance.primaryFocus?.unfocus();
          showApprovalSheet(context, s.waitingKey!);
        } else {
          collapsed.value = null;
        }
      },
      semanticLabel: '展开等你处理的事',
      child: Container(
        height: 36,
        padding: const EdgeInsets.fromLTRB(12, 0, 10, 0),
        decoration: BoxDecoration(
          color: t.amberSoft,
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [BoxShadow(color: Color(0x298A4B00), blurRadius: 16, offset: Offset(0, 6))],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PaIcon(PaIcons.clock, size: 13, color: t.amber),
            const SizedBox(width: 6),
            Flexible(child: EveryMinute(builder: (_) {
              final left = item == null ? null : waitShort(item.approval);
              return Text(
                left == null ? '${s.waitingCount} 件等你' : '${s.waitingCount} 件等你 · $left',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.amber),
              );
            })),
            const SizedBox(width: 6),
            PaIcon(PaIcons.chevronDown, size: 14, color: t.amber),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Greeting

class _Greeting extends StatelessWidget {
  const _Greeting({required this.mode});
  final _Mode mode;
  @override
  Widget build(BuildContext context) {
    return PaSelector<int>(
      selector: (c) => c.pendingApprovals.length,
      builder: (context, waiting, _) => EveryMinute(builder: (context) {
        final t = PaTokens.of(context);
        final (line2, color) = switch (mode) {
          _Mode.offline => ('她暂时联系不上', t.isDark ? t.title2 : const Color(0xFF76768A)),
          _Mode.missed => ('她刚才想你了', t.isDark ? t.title2 : const Color(0xFF8E6A8A)),
          _Mode.normal => (waiting > 0 ? '$waiting 件事等你点头' : '今天没别的要你定', t.title2),
        };
        return BigTitle(greeting(DateTime.now()), line2, line2Color: color);
      }),
    );
  }
}

class _PermissionRow extends StatelessWidget {
  const _PermissionRow({required this.onAllow});
  final VoidCallback onAllow;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: PaCard(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            IconDisc(PaIcons.bell, fg: Disc.purple.$1, bg: Disc.purple.$2, size: 32),
            const SizedBox(width: 10),
            Expanded(child: Text('打开通知，她才叫得到你', style: PaText.body.copyWith(color: t.ink))),
            PaButton('打开', kind: BtnKind.primary, height: 36, onTap: onAllow),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Stage: hero card over the thread

class _Stage extends StatelessWidget {
  const _Stage({required this.mode, required this.collapsed, required this.compact});
  final bool compact;
  final _Mode mode;
  final ValueNotifier<String?> collapsed;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: collapsed,
      builder: (context, collapsedKey, _) => PaSelector<(String?, int, String?, String?)>(
        selector: (c) {
          final p = c.pendingApprovals;
          final first = p.isEmpty ? null : p.first;
          return (first?.id, p.length, first?.chosenButton, _Derived.missed(c)?.key);
        },
        builder: (context, s, _) {
          final c = PaScope.read(context);
          final firstKey = s.$1;
          if (compact) {
            return Column(children: [
              if (mode == _Mode.offline)
                TextButton.icon(onPressed: c.retry, icon: const Icon(Icons.refresh), label: const Text('离线 · 重试')),
              if (mode == _Mode.missed)
                TextButton(onPressed: c.isOnline ? () => PaScope.startNativeCall(context) : null,
                    child: const Text('有未接来电 · 打回去')),
              Expanded(child: _ThreadList(mode: mode, faded: false)),
            ]);
          }
          Widget? hero;
          var overlap = true;
          switch (mode) {
            case _Mode.offline:
              overlap = false;
              hero = Column(
                key: const ValueKey('offline'),
                mainAxisSize: MainAxisSize.min,
                children: [
                  const _OfflineHero(),
                  if (firstKey != null) ...[
                    const SizedBox(height: 12),
                    OfflineApprovalCard(item: c.store.item(firstKey)!),
                  ],
                ],
              );
            case _Mode.missed:
              overlap = false;
              hero = _MissedHero(key: ValueKey('missed-${s.$4}'), call: _Derived.missed(c)!);
            case _Mode.normal:
              if (firstKey != null && collapsedKey != firstKey) {
                hero = _WaitingDeck(
                  key: const ValueKey('waiting'),
                  onCollapse: () => collapsed.value = firstKey,
                );
              }
          }
          return _HeroOverThread(
            hero: hero == null
                ? null
                : Padding(padding: const EdgeInsets.only(top: 18), child: hero),
            overlap: overlap ? 40 : -6,
            thread: _ThreadList(mode: mode, faded: hero != null),
          );
        },
      ),
    );
  }
}

/// The things waiting for the user, one card at a time. Swipe sideways or tap
/// the counter for the next one.
class _WaitingDeck extends StatefulWidget {
  const _WaitingDeck({super.key, required this.onCollapse});
  final VoidCallback onCollapse;
  @override
  State<_WaitingDeck> createState() => _WaitingDeckState();
}

class _WaitingDeckState extends State<_WaitingDeck> {
  /// Card on screen, and where it sat in the queue.
  String? _shown;
  int _at = 0;
  DateTime? _swappedAt;

  /// A card that just slid under the finger must not take the second half of a
  /// double tap as its answer.
  bool _settled() {
    final at = _swappedAt;
    return at == null || clock.now().difference(at) > const Duration(milliseconds: 500);
  }

  void _step(List<ThreadItem> pending, int by) {
    final next = pending[(_at + by) % pending.length];
    if (next.id == _shown) return;
    setState(() => _shown = next.id);
  }

  @override
  Widget build(BuildContext context) => PaSelector<(int, bool)>(
        selector: (c) => (c.store.revision, c.isOnline),
        builder: (context, _, _) {
          final pending = PaScope.read(context).pendingApprovals;
          if (pending.isEmpty) return const SizedBox.shrink();
          final found = pending.indexWhere((i) => i.id == _shown);
          final at = found < 0 ? 0 : found;
          final item = pending[at];
          if (_lastBuilt != null && _lastBuilt != item.id) _swappedAt = clock.now();
          _lastBuilt = item.id;
          _shown = item.id;
          _at = at;
          final many = pending.length > 1;
          return GestureDetector(
            onHorizontalDragEnd: !many
                ? null
                : (d) {
                    final v = d.primaryVelocity ?? 0;
                    if (v.abs() > 200) _step(pending, v < 0 ? 1 : -1);
                  },
            child: _Lift(
              key: ValueKey('wait-${item.id}'),
              child: WaitingHero(
                item: item,
                position: at + 1,
                total: pending.length,
                settled: _settled,
                onNext: many ? () => _step(pending, 1) : null,
                onCollapse: widget.onCollapse,
              ),
            ),
          );
        },
      );

  String? _lastBuilt;
}

/// Hero entrance: drops from 10px above and .97 scale (0.45s).
class _Lift extends StatelessWidget {
  const _Lift({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 450),
        curve: const Cubic(.2, .8, .2, 1),
        child: child,
        builder: (_, v, child) => Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, -10 * (1 - v)),
            child: Transform.scale(scale: .97 + .03 * v, child: child),
          ),
        ),
      );
}

/// Lays the thread out under the hero, starting [overlap] px above the hero's
/// bottom edge; the hero paints on top.
class _HeroOverThread extends StatelessWidget {
  const _HeroOverThread({required this.hero, required this.thread, required this.overlap});
  final Widget? hero;
  final Widget thread;
  final double overlap;

  @override
  Widget build(BuildContext context) {
    return CustomMultiChildLayout(
      delegate: _OverlapDelegate(hero != null ? overlap : 0),
      children: [
        LayoutId(id: #thread, child: thread),
        if (hero != null)
          LayoutId(
            id: #hero,
            child: AnimatedSize(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: hero,
            ),
          ),
      ],
    );
  }
}

class _OverlapDelegate extends MultiChildLayoutDelegate {
  _OverlapDelegate(this.overlap);
  final double overlap;

  @override
  void performLayout(Size size) {
    var top = 0.0;
    if (hasChild(#hero)) {
      final h = layoutChild(#hero, BoxConstraints(maxWidth: size.width, minWidth: size.width, maxHeight: size.height));
      positionChild(#hero, Offset.zero);
      top = (h.height - overlap).clamp(0, size.height);
    }
    layoutChild(#thread, BoxConstraints.tight(Size(size.width, size.height - top)));
    positionChild(#thread, Offset(0, top));
  }

  @override
  bool shouldRelayout(_OverlapDelegate old) => old.overlap != overlap;
}

class _OfflineHero extends StatelessWidget {
  const _OfflineHero();
  @override
  Widget build(BuildContext context) {
    return PaSelector<(ConnPhase, StopReason?, String?, String?)>(
      selector: (c) => (c.connState.phase, c.connState.stopReason, c.offlineSince?.toIso8601String(), c.avatarPath),
      builder: (context, s, _) {
        final c = PaScope.read(context);
        final stop = s.$1 == ConnPhase.stopped ? s.$2 : null;
        final since = c.offlineSince;
        final (title, sub, action) = switch (stop) {
          StopReason.replaced => ('这台手机在别处又连了一次', '新的连接把这里顶掉了', '在这里重连'),
          StopReason.version => ('主机和 App 对不上了', '更新 App 后再连', null),
          _ => ('手机找不到她', '消息先存本机，重连后自动发送', '重试'),
        };
        return HeroCard(
          tone: HeroTone.offline,
          tag: since == null ? '离线' : '离线 · ${hm(since)} 起',
          tagIcon: PaIcons.wifiOff,
          title: title,
          subtitle: sub,
          avatarPath: s.$4,
          catMotion: CatMotion.none,
          actions: [
            if (action != null)
              PaButton(action,
                  kind: BtnKind.heroPrimary,
                  height: 36,
                  padding: 18,
                  fg: Pa.ink,
                  busy: s.$1 == ConnPhase.connecting,
                  onTap: c.retry),
            if (c.pairing?.remote == null && stop == null)
              PaButton('打开 Tailscale', kind: BtnKind.heroSecondary, height: 36, onTap: _openTailscale),
          ],
        );
      },
    );
  }

  static Future<void> _openTailscale() async {
    if (Platform.isAndroid &&
        await launchUrl(Uri.parse('android-app://com.tailscale.ipn'), mode: LaunchMode.externalApplication)
            .catchError((_) => false)) {
      return;
    }
    await launchUrl(Uri.parse('https://tailscale.com/download'), mode: LaunchMode.externalApplication)
        .catchError((_) => false);
  }
}

class _MissedHero extends StatelessWidget {
  const _MissedHero({super.key, required this.call});
  final MissedCall call;
  @override
  Widget build(BuildContext context) {
    final c = PaScope.read(context);
    return HeroCard(
      tone: HeroTone.missed,
      tag: '${hm(call.at)} · 你在忙',
      tagIcon: PaIcons.heart,
      title: '没事，就是想你了',
      avatarPath: c.avatarPath,
      catMotion: CatMotion.wave,
      actions: [
        PaButton('打回去',
            kind: BtnKind.heroPrimary,
            height: 36,
            padding: 16,
            icon: PaIcons.phone,
            fg: const Color(0xFF8A3466),
            onTap: c.isOnline
                ? () {
                    unawaited(c.setUiPreference('missed-dismissed', call.key).then((_) {}));
                    PaScope.startNativeCall(context);
                  }
                : null),
        PaButton('明天聊', kind: BtnKind.heroSecondary, height: 36, onTap: () async {
          await c.setUiPreference('missed-dismissed', call.key);
          try {
            await c.sendMessage('明天聊');
          } on SendException catch (_) {}
        }),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Thread

class _ThreadList extends StatelessWidget {
  const _ThreadList({required this.mode, required this.faded});
  final _Mode mode;
  final bool faded;

  @override
  Widget build(BuildContext context) {
    return PaSelector<(int, bool, bool)>(
      selector: (c) => (c.store.revision, c.isOffline, c.typing && c.isOnline),
      builder: (context, s, _) {
        final c = PaScope.read(context);
        final rows = _Derived.rows(c);
        final offline = s.$2;
        final typing = s.$3;
        final count = rows.length + (typing ? 1 : 0);
        if (rows.isEmpty) return _Empty(online: c.isOnline);
        Widget list = ListView.builder(
          reverse: true,
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 12),
          itemCount: count,
          // Rows are mostly short; a modest cache keeps fast flings smooth
          // without building the whole history.
          scrollCacheExtent: const ScrollCacheExtent.pixels(600),
          findChildIndexCallback: (key) {
            if (key is! ValueKey<String>) return null;
            final i = rows.indexWhere((r) => r.key == key.value);
            return i < 0 ? null : count - 1 - i;
          },
          itemBuilder: (context, i) {
            if (typing && i == 0) return const TypingBubble(key: ValueKey('typing'));
            final spec = rows[rows.length - 1 - (i - (typing ? 1 : 0))];
            return KeyedSubtree(
              key: ValueKey(spec.key),
              child: RepaintBoundary(child: buildRow(context, spec, offline: offline)),
            );
          },
        );
        if (faded) {
          list = ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: const [Color(0x00000000), Color(0xFF000000)],
              stops: [0, (56 / r.height).clamp(0, 1)],
            ).createShader(r),
            child: list,
          );
        }
        return list;
      },
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.online});
  final bool online;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Align(
      alignment: Alignment.bottomLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        child: Text(online ? '她有事会先开口。' : '连上之后，她说的话会出现在这里。',
            style: PaText.caption.copyWith(color: t.muted)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Composer (§3.1 输入栏)

class Composer extends StatefulWidget {
  const Composer({super.key, this.maxLines = 5});
  final int maxLines;
  @override
  State<Composer> createState() => ComposerState();
}

class ComposerState extends State<Composer> with WidgetsBindingObserver {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final List<OutgoingFile> _files = [];
  (String, String)? _replyTo;
  bool _sending = false;
  bool _hasText = false;

  /// Resting: a single line that is tapped to type and held to talk. Once she
  /// types, or anything is waiting to be sent, it is an ordinary text field.
  bool get _resting => _nothingWritten && !_focus.hasFocus;
  bool get _nothingWritten => _blank && _files.isEmpty && _replyTo == null;
  bool _blank = true;
  bool _keyboard = false;
  final _field = GlobalKey();

  static const _draftKey = 'ui.draft';
  Timer? _draftTimer;
  String _savedText = '';
  late final AppLifecycleListener _lifecycle;

  bool _holding = false;
  VoiceTake? _take;
  Timer? _takeLimit;

  @override
  void initState() {
    super.initState();
    _restoreDraft();
    _blank = _text.text.isEmpty;
    _focus.addListener(_onFocusChange);
    WidgetsBinding.instance.addObserver(this);
    _lifecycle = AppLifecycleListener(onHide: () {
      _draftTimer?.cancel();
      _saveDraft();
      unawaited(_endVoice(discard: true));
    });
    // Only flip the send/voice key when emptiness changes, not per keystroke.
    _text.addListener(() {
      final has = _text.text.trim().isNotEmpty;
      final blank = _text.text.isEmpty;
      if (has != _hasText || blank != _blank) {
        setState(() {
          _hasText = has;
          _blank = blank;
        });
      }
      if (_text.text != _savedText) _draftChanged();
    });
    ComposerFocus.target.addListener(_onFocusRequest);
    ComposerFill.target.addListener(_onFillRequest);
  }

  void _onFocusChange() => setState(() {});

  /// Back hides the keyboard but leaves the field focused, where holding pastes.
  @override
  void didChangeMetrics() {
    final keyboard = View.of(context).viewInsets.bottom > 0;
    if (_keyboard && !keyboard && _nothingWritten) _focus.unfocus();
    _keyboard = keyboard;
  }

  void _onFillRequest() {
    final t = ComposerFill.target.value;
    if (t == null) return;
    ComposerFill.target.value = null;
    fill(text: t.$1, files: t.$2);
  }

  @override
  void dispose() {
    ComposerFocus.target.removeListener(_onFocusRequest);
    ComposerFill.target.removeListener(_onFillRequest);
    // The store may already belong to another pairing, so nothing is saved here.
    _draftTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _lifecycle.dispose();
    _holding = false;
    _takeLimit?.cancel();
    if (_take case final take? when take.startedAt.value != null) unawaited(_discard(take.recorder));
    _take = null;
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onFocusRequest() {
    final t = ComposerFocus.target.value;
    if (t == null) return;
    ComposerFocus.target.value = null;
    setState(() => _replyTo = t);
    _draftChanged();
    _focus.requestFocus();
  }

  // ---- draft: survives the app being closed or reclaimed ------------------

  void _restoreDraft() {
    final raw = PaScope.read(context).store.meta(_draftKey);
    if (raw == null) return;
    try {
      final d = jsonDecode(raw) as Map<String, dynamic>;
      _text.text = _savedText = d['text'] as String? ?? '';
      _hasText = _text.text.trim().isNotEmpty;
      for (final f in (d['files'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        final path = f['path'] as String;
        if (!File(path).existsSync()) continue;
        _files.add(OutgoingFile(path: path, mime: f['mime'] as String, name: f['name'] as String?, size: f['size'] as int?));
      }
      final reply = d['replyTo'] as List?;
      if (reply != null) _replyTo = (reply[0] as String, reply[1] as String);
    } on Object {
      // An unreadable draft is not worth blocking the composer for.
    }
  }

  void _draftChanged() {
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), _saveDraft);
  }

  void _saveDraft() {
    // While a message is on its way the stored draft still holds it.
    if (!mounted || _sending) return;
    final reply = _replyTo;
    _savedText = _text.text;
    final empty = _text.text.isEmpty && _files.isEmpty && reply == null;
    final store = PaScope.read(context).store;
    final next = empty
        ? null
        : jsonEncode({
            'text': _text.text,
            if (_files.isNotEmpty)
              'files': [
                for (final f in _files) {'path': f.path, 'mime': f.mime, 'name': f.name, 'size': f.size},
              ],
            if (reply != null) 'replyTo': [reply.$1, reply.$2],
          });
    if (store.meta(_draftKey) != next) unawaited(store.setMeta(_draftKey, next));
  }

  // ---- voice messages ------------------------------------------------------

  // The placeholder explains the gesture until it has been used a few times.
  static const _learntKey = 'ui.voiceNotes';
  static const _learntAfter = 3;

  int get _voiceNotesSent => int.tryParse(PaScope.read(context).store.meta(_learntKey) ?? '') ?? 0;

  void _countVoiceNote() {
    final sent = _voiceNotesSent;
    if (sent >= _learntAfter) return;
    setState(() => unawaited(PaScope.read(context).store.setMeta(_learntKey, '${sent + 1}')));
  }

  void _tell(String message) {
    if (mounted) showHint(ScaffoldMessenger.of(context), message);
  }

  Future<void> _discard(VoiceNoteRecorder recorder) async {
    try {
      await recorder.cancel();
    } on Exception {
      // Nothing was recorded.
    } finally {
      await recorder.dispose();
    }
  }

  Future<void> _beginVoice() async {
    if (_take != null || _holding) return;
    if (_sending) return _tell('上一条还在发，稍等一下');
    _holding = true;
    final recorder = VoiceNoteRecorder.create();
    final take = VoiceTake(recorder);
    try {
      if (!await recorder.hasPermission(request: false)) {
        // The system dialog takes the finger away, so this press only asks.
        _holding = false;
        final allowed = await recorder.hasPermission(request: true);
        await recorder.dispose();
        _tell(allowed ? '可以录音了，按住说话' : '请在系统设置里允许 PA 使用麦克风');
        return;
      }
      if (!mounted || !_holding) return await recorder.dispose();
      setState(() => _take = take);
      await recorder.start();
    } on Exception {
      _holding = false;
      if (mounted) setState(() => _take = null);
      await _discard(recorder);
      _tell('录音没打开，稍后再试');
      return;
    }
    // Let go while the microphone was still opening.
    if (!identical(_take, take)) return _discard(recorder);
    unawaited(HapticFeedback.mediumImpact());
    _takeLimit = Timer(voiceNoteLimit, _endVoice);
    take.startedAt.value = clock.now();
  }

  Future<void> _endVoice({bool discard = false}) async {
    _holding = false;
    _takeLimit?.cancel();
    final take = _take;
    if (take == null) return;
    final length = take.length;
    final live = take.startedAt.value != null;
    if (mounted) {
      setState(() => _take = null);
    } else {
      _take = null;
    }
    final short = length < const Duration(seconds: 1);
    if (discard || take.cancelling.value || short) {
      if (live) await _discard(take.recorder); // else _beginVoice still holds it
      if (short && !discard && !take.cancelling.value) _tell('太短了，按住多说一会儿');
      return;
    }
    String? path;
    try {
      path = await take.recorder.stop();
    } on Exception {
      path = null;
    } finally {
      await take.recorder.dispose();
    }
    if (!mounted) return;
    if (path == null || !File(path).existsSync()) return _tell('没录上，再试一次');
    final note = OutgoingFile(path: path, mime: voiceNoteMime, name: voiceNoteName(length), size: File(path).lengthSync());
    final c = PaScope.read(context);
    final pairing = c.pairing;
    try {
      await c.sendMessage('', files: [note]);
      if (mounted && identical(pairing, c.pairing)) _countVoiceNote();
    } on SendException catch (e) {
      _tell(e.message);
      // Keep the recording next to whatever is being written.
      if (mounted && identical(pairing, c.pairing)) {
        setState(() => _files.add(note));
        _draftChanged();
      }
    }
  }

  bool get _hasContent => _hasText || _files.isNotEmpty;

  // ---- commands: "/" changes settings on the host, nothing goes to the chat -

  /// Null while an ordinary message is being written.
  QuickInput? get _command => _files.isEmpty && _replyTo == null ? QuickInput.parse(_text.text) : null;
  bool _applying = false;

  void _setText(String text) =>
      _text.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));

  Future<void> _runCommand(QuickInput input) async {
    if (_applying) return;
    final command = input.command;
    if (command == null) {
      if (input.name.isEmpty) return;
      if (input.matches.length == 1) return _setText('/${input.matches.first.name} ');
      final meant = input.suggestion;
      return _tell(meant == null ? '没有 /${input.name} 这个命令' : '没有 /${input.name}，是不是 /${meant.name}？');
    }
    final arg = input.arg ?? '';
    final typed = _text.text;
    if (command == QuickCommand.stop) {
      if (arg.isNotEmpty) return _tell(noMatch(command, arg));
      setState(() => _applying = true);
      final done = await stopHer(context);
      if (!mounted) return;
      setState(() => _applying = false);
      if (done && _text.text == typed) _text.clear();
      return;
    }
    if (arg.isEmpty) return _setText('/${command.name} ');
    setState(() => _applying = true);
    try {
      final c = PaScope.read(context);
      final settings = await c.loadHostSettings();
      if (!mounted) return;
      final options = matchOptions(command, settings, clock.now(), arg);
      if (options.length != 1) return _tell(options.isEmpty ? noMatch(command, arg) : '有几个都对得上，点一个');
      if (await applyQuickOption(context, options.single) && mounted && _text.text == typed) _text.clear();
    } on Exception catch (e) {
      _tell(settingsProblem(e));
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _send() async {
    if (!_hasContent || _sending) return;
    if (_command case final input?) return _runCommand(input);
    final c = PaScope.read(context);
    final draft = _text.value;
    final files = List.of(_files);
    final reply = _replyTo;
    final pairing = c.pairing;
    // The composer belongs to the next message while this one uploads.
    setState(() {
      _sending = true;
      _text.clear();
      _files.clear();
      _replyTo = null;
    });
    var sent = false;
    try {
      await c.sendMessage(draft.text, files: files, replyTo: reply?.$1);
      sent = true;
    } on SendException catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) {
        setState(() {
          _sending = false;
          if (!sent && identical(pairing, c.pairing)) {
            if (_text.text.isEmpty) {
              _text.value = draft.copyWith(composing: TextRange.empty);
            } else if (draft.text.isNotEmpty) {
              final merged = '${draft.text}\n${_text.text}';
              _text.value = TextEditingValue(text: merged, selection: TextSelection.collapsed(offset: merged.length));
            }
            _files.insertAll(0, files);
            _replyTo ??= reply;
          }
        });
        if (identical(pairing, c.pairing)) _saveDraft();
      }
    }
  }

  Future<void> _attach() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHandle(),
              const SizedBox(height: 8),
              RowGroup(children: [
                PaRow(title: '拍照', disc: (PaIcons.camera, Disc.green), onTap: () => Navigator.pop(ctx, 'camera')),
                PaRow(title: '相册', disc: (PaIcons.image, Disc.indigo), onTap: () => Navigator.pop(ctx, 'image')),
                PaRow(title: '文件', disc: (PaIcons.file, Disc.grey), onTap: () => Navigator.pop(ctx, 'file')),
              ]),
              const SizedBox(height: 12),
              RowGroup(children: [
                PaRow(
                  title: '快捷设置',
                  subtitle: '也可以直接打 /',
                  disc: (PaIcons.gear, Disc.grey),
                  onTap: () => Navigator.pop(ctx, 'settings'),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'settings') return showQuickSettings(context);
    if (choice == 'camera') {
      final path = await Navigator.of(context).push(MaterialPageRoute<String>(
        fullscreenDialog: true,
        builder: (_) => const CaptureScreen(),
      ));
      if (path == null) return;
      final taken = clock.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final name = '照片-${taken.year}${two(taken.month)}${two(taken.day)}-${two(taken.hour)}${two(taken.minute)}${two(taken.second)}.jpg';
      _addFiles([OutgoingFile(path: path, mime: 'image/jpeg', name: name, size: await File(path).length())]);
      return;
    }
    final List<PlatformFile> res;
    try {
      res = await FilePicker.pickFiles(type: choice == 'image' ? FileType.image : FileType.any);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('打不开文件选择')));
      return;
    }
    final picked = <OutgoingFile>[];
    for (final f in res) {
      var path = f.path;
      if (path == null) {
        final dir = await getTemporaryDirectory();
        final out = File('${dir.path}/pick-${DateTime.now().microsecondsSinceEpoch}-${f.name}');
        await out.writeAsBytes(await f.xFile.readAsBytes());
        path = out.path;
      }
      picked.add(OutgoingFile(path: path, mime: mimeForName(f.name), name: f.name, size: await File(path).length()));
    }
    _addFiles(picked);
  }

  void _addFiles(List<OutgoingFile> files) {
    if (!mounted || files.isEmpty) return;
    setState(() => _files.addAll(files));
    _draftChanged();
  }

  /// Drops shared content into the composer (share sheet).
  void fill({String? text, List<OutgoingFile> files = const []}) {
    setState(() {
      if (text != null && text.isNotEmpty) {
        _text.text = _text.text.isEmpty ? text : '${_text.text}\n$text';
        _text.selection = TextSelection.collapsed(offset: _text.text.length);
      }
      _files.addAll(files);
    });
    _draftChanged();
    _focus.requestFocus();
  }

  /// Follows the text on its own, so typing does not rebuild the composer.
  Widget _commandList(PaTokens t) => ValueListenableBuilder(
        valueListenable: _text,
        builder: (context, _, _) {
          final input = _command;
          if (input == null || input.command == null && input.matches.isEmpty) return const SizedBox.shrink();
          final media = MediaQuery.of(context);
          final typed = _text.text;
          return Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: QuickSettingsList(
                input: input,
                maxHeight: ((media.size.height - media.viewInsets.bottom) * .4).clamp(60, 260),
                onCommand: (c) => _setText('/${c.name} '),
                onDone: () {
                  if (_text.text == typed) _text.clear();
                },
              ),
            ),
            Divider(height: 1, thickness: 1, color: t.divider),
            const SizedBox(height: 10),
          ]);
        },
      );

  Widget _input(PaTokens t, String hint) => Container(
        key: _field,
        padding: const EdgeInsets.only(left: 6),
        // maxLines: 1 also filters out pasted line breaks. Limit the
        // viewport only so a short screen still accepts multiline text.
        constraints: widget.maxLines == 1
            ? BoxConstraints(maxHeight: MediaQuery.textScalerOf(context).scale(PaText.input.fontSize!) * PaText.input.height! + 4)
            : null,
        child: TextField(
          controller: _text,
          focusNode: _focus,
          minLines: 1,
          maxLines: widget.maxLines == 1 ? 2 : widget.maxLines,
          textInputAction: TextInputAction.newline,
          style: PaText.input.copyWith(color: t.ink),
          cursorColor: t.accent,
          decoration: InputDecoration(
            isCollapsed: true,
            contentPadding: const EdgeInsets.symmetric(vertical: 2),
            border: InputBorder.none,
            hintText: hint,
            hintMaxLines: 1,
            hintStyle: PaText.input.copyWith(color: t.placeholder, overflow: TextOverflow.ellipsis),
          ),
        ),
      );

  Widget _plusButton(PaTokens t) => RoundButton(
        largeTarget: true,
        icon: PaIcons.plus,
        label: '更多',
        size: 36,
        iconSize: 18,
        bg: t.card,
        fg: t.text2,
        shadow: const [],
        border: Border.all(color: t.hairline),
        onTap: _attach,
      );

  Widget _sendOrCall(PaTokens t, {required bool offline, required bool online}) => AnimatedSwitcher(
        key: const ValueKey('send-or-call'),
        duration: const Duration(milliseconds: 160),
        transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
        child: _hasContent || _sending
            ? RoundButton(
                key: const ValueKey('send'),
                largeTarget: true,
                icon: PaIcons.arrowUp,
                label: '发送',
                iconSize: 18,
                bg: t.ink,
                fg: t.onInk,
                shadow: Pa.buttonShadow,
                onTap: _sending || _applying ? null : _send,
              )
            : RoundButton(
                key: const ValueKey('call'),
                largeTarget: true,
                icon: PaIcons.phone,
                label: offline ? '通话（离线不可用）' : '和她通话',
                bg: online ? t.ink : (t.isDark ? t.fill : const Color(0xFFE2E2EA)),
                fg: online ? t.onInk : t.placeholder,
                shadow: online ? Pa.buttonShadow : const [],
                onTap: online ? () => PaScope.startNativeCall(context) : null,
              ),
      );

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return PaSelector<(bool, bool, String)>(
      selector: (c) => (c.isOffline, c.isOnline, c.agentName),
      builder: (context, s, _) {
        final button = _sendOrCall(t, offline: s.$1, online: s.$2);
        final greeting = '跟${s.$3 == '她' ? '猫猫' : s.$3}说点什么…';
        final take = _take;
        if (_resting || take != null) {
          final hint = _voiceNotesSent < _learntAfter ? '点一下打字，按住说话' : greeting;
          return PaComposerSurface(
            padding: const EdgeInsets.fromLTRB(8, 8, 10, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (take == null) _plusButton(t),
                Expanded(
                  // Same place in the tree throughout: replacing it would drop
                  // the finger that is holding it.
                  key: const ValueKey('hold'),
                  child: _HoldToTalk(
                    label: take == null ? hint : null,
                    onTap: _focus.requestFocus,
                    onStart: _beginVoice,
                    onMove: (dy) => _take?.cancelling.value = dy < -64,
                    onEnd: _endVoice,
                    onCancel: () => _endVoice(discard: true),
                    child: take != null
                        ? Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: VoiceTakeBar(take: take))
                        : ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              heightFactor: 1,
                              child: IgnorePointer(child: _input(t, hint)),
                            ),
                          ),
                  ),
                ),
                if (take == null) ...[const SizedBox(width: 6), button],
              ],
            ),
          );
        }
        return PaComposerSurface(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _commandList(t),
              if (_replyTo != null)
                _ContextChip(
                  label: '说说「${_replyTo!.$2}」要改哪里',
                  onClose: () {
                    setState(() => _replyTo = null);
                    _draftChanged();
                  },
                ),
              if (_files.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                    children: [
                      for (final f in _files)
                        _StagedFile(
                          file: f,
                          onRemove: () {
                            setState(() => _files.remove(f));
                            _draftChanged();
                          },
                        ),
                    ],
                  )),
                ),
              _input(t, greeting),
              const SizedBox(height: 8),
              Row(children: [_plusButton(t), const Spacer(), button]),
            ],
          ),
        );
      },
    );
  }
}

/// Tap to type; holding for 0.3 s starts a recording.
class _HoldToTalk extends StatelessWidget {
  const _HoldToTalk({
    required this.child,
    required this.label,
    required this.onTap,
    required this.onStart,
    required this.onMove,
    required this.onEnd,
    required this.onCancel,
  });
  final Widget child;

  /// Read out instead of the child, unless null.
  final String? label;
  final VoidCallback onTap;
  final VoidCallback onStart;
  final ValueChanged<double> onMove;
  final VoidCallback onEnd;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r.onTap = onTap,
          ),
          LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 300)),
            (r) => r
              ..onLongPressStart = ((_) => onStart())
              ..onLongPressMoveUpdate = ((d) => onMove(d.offsetFromOrigin.dy))
              ..onLongPressEnd = ((_) => onEnd())
              ..onLongPressCancel = onCancel,
          ),
        },
        child: Semantics(
          label: label,
          onTapHint: label == null ? null : '打字',
          onLongPressHint: label == null ? null : '说话',
          excludeSemantics: label != null,
          child: child,
        ),
      );
}

class _ContextChip extends StatelessWidget {
  const _ContextChip({required this.label, required this.onClose});
  final String label;
  final VoidCallback onClose;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          PaIcon(PaIcons.pencil, size: 14, color: t.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: t.accent)),
          ),
          Pressable(
            onTap: onClose,
            semanticLabel: '取消',
            child: SizedBox.square(dimension: 32, child: Center(child: PaIcon(PaIcons.close, size: 16, color: t.muted))),
          ),
        ],
      ),
    );
  }
}

class _StagedFile extends StatelessWidget {
  const _StagedFile({required this.file, required this.onRemove});
  final OutgoingFile file;
  final VoidCallback onRemove;
  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Container(
      height: 44,
      padding: const EdgeInsets.only(left: 4),
      decoration: BoxDecoration(color: t.fill, borderRadius: BorderRadius.circular(14)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (file.kind == 'image')
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.file(File(file.path), width: 36, height: 36, fit: BoxFit.cover, cacheWidth: (36 * dpr).round()),
            )
          else
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: PaIcon(PaIcons.file, size: 18, color: t.text2),
            ),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Text(file.name ?? '文件',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: t.ink)),
          ),
          Pressable(
            onTap: onRemove,
            semanticLabel: '移除',
            child: SizedBox.square(dimension: 36, child: Center(child: PaIcon(PaIcons.close, size: 14, color: t.muted))),
          ),
        ],
      ),
    );
  }
}

/// Opens 看板 / 事件 / 她做了什么.
void openDashboard(BuildContext context, DashboardPage page) {
  FocusManager.instance.primaryFocus?.unfocus();
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => DashboardScreen(page)));
}

