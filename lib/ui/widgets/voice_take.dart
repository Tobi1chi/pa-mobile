// What the composer shows while a voice message is being recorded.

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';

import '../../media/voice_note.dart';
import '../theme.dart';

/// One recording in progress.
class VoiceTake {
  VoiceTake(this.recorder);
  final VoiceNoteRecorder recorder;

  /// Set once the microphone is live; opening it can take a moment.
  final startedAt = ValueNotifier<DateTime?>(null);

  /// The finger is far enough up that letting go discards the recording.
  final cancelling = ValueNotifier(false);
  Duration get length {
    final at = startedAt.value;
    return at == null ? Duration.zero : clock.now().difference(at);
  }
}

class VoiceTakeBar extends StatefulWidget {
  const VoiceTakeBar({super.key, required this.take});
  final VoiceTake take;
  @override
  State<VoiceTakeBar> createState() => _VoiceTakeBarState();
}

class _VoiceTakeBarState extends State<VoiceTakeBar> {
  static const _bars = 24;
  final _levels = List<double>.filled(_bars, 0, growable: true);
  StreamSubscription<double>? _sub;
  late final Timer _tick;

  @override
  void initState() {
    super.initState();
    widget.take.startedAt.addListener(_live);
    _live();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => setState(() {}));
  }

  void _live() {
    if (widget.take.startedAt.value == null || _sub != null) return;
    _sub = widget.take.recorder.levels.listen((v) => setState(() => _levels
      ..removeAt(0)
      ..add(v)));
  }

  @override
  void dispose() {
    widget.take.startedAt.removeListener(_live);
    _tick.cancel();
    unawaited(_sub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = PaTokens.of(context);
    final s = widget.take.length.inSeconds;
    return ListenableBuilder(
      listenable: Listenable.merge([widget.take.cancelling, widget.take.startedAt]),
      builder: (context, _) {
        final cancelling = widget.take.cancelling.value;
        final live = widget.take.startedAt.value != null;
        final color = cancelling ? t.danger : live ? t.accent : t.muted;
        final hint = cancelling ? '松开取消' : live ? '松开发送 · 上滑取消' : '正在打开麦克风…';
        return Semantics(
          liveRegion: true,
          label: live && !cancelling ? '正在录音，松开发送，上滑取消' : hint,
          excludeSemantics: true,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            // The finger covers the lower part, so the words go on top.
            Text(hint, style: PaText.caption.copyWith(color: cancelling ? t.danger : t.muted)),
            const SizedBox(height: 10),
            Row(children: [
              Text('${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}',
                  style: PaText.input.copyWith(
                      color: color, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
              const SizedBox(width: 12),
              Expanded(
                child: SizedBox(
                  height: 24,
                  child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                    for (final v in _levels)
                      Container(
                        width: 3,
                        height: 3 + 21 * v,
                        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
                      ),
                  ]),
                ),
              ),
            ]),
            const SizedBox(height: 10),
          ]),
        );
      },
    );
  }
}
