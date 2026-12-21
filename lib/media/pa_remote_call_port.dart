import 'call_media.dart';

/// Provider events are reduced identically after a fresh join or UI reattachment.
abstract final class PaRemoteCallMediaPort {
  static CallMediaSnapshot? reduceVoiceControl(CallMediaSnapshot s, Map<String, dynamic> j) {
    switch (j['type']) {
      case 'hello.ok':
      case 'welcome':
        var next = s.copyWith(
          resumeToken: j['resumeToken'] as String? ?? s.resumeToken,
        );
        if (j['tasks'] case final List<dynamic> tasks) {
          next = next.copyWith(tasks: _tasksAfter(const [], tasks.whereType<Map<String, dynamic>>()));
        }
        if (j['captions'] case final List<dynamic> captions) {
          for (final c in captions.whereType<Map<String, dynamic>>()) {
            next = _withCaption(next, c);
          }
        }
        return next;
      case 'caption':
      case 'transcript':
        return _withCaption(s, j);
      case 'state':
        if (j['connection'] == 'ended') return s.copyWith(phase: CallPhase.ended);
        final speaker = switch (j['floor'] ?? j['mode']) {
          'assistant' || 'speaking' => CallSpeakerMode.assistantSpeaking,
          'user' || 'both' => CallSpeakerMode.userSpeaking,
          'quiet' || 'listening' => CallSpeakerMode.listening,
          _ => s.speaker,
        };
        final phase = switch (j['connection']) {
          'live' => CallPhase.live,
          'reconnecting' => CallPhase.reconnecting,
          'idle' || 'connecting' => CallPhase.connecting,
          _ => s.phase,
        };
        return s.copyWith(phase: phase, speaker: speaker, clearNotice: phase == CallPhase.live && s.phase != phase);
      case 'task':
        final task = j['task'];
        return task is Map<String, dynamic> ? s.copyWith(tasks: _tasksAfter(s.tasks, [task])) : null;
      case 'notice':
        return s.copyWith(notice: j['text'] as String?);
    }
    return null;
  }

  static CallMediaSnapshot _withCaption(CallMediaSnapshot s, Map<String, dynamic> c) {
    final text = (c['text'] as String?) ?? '';
    if (c['role'] == 'user') {
      return s.copyWith(userCaption: text, speaker: c['final'] == true ? null : CallSpeakerMode.userSpeaking);
    }
    return s.copyWith(assistantCaption: text);
  }

  /// pa-voice TaskView: {id, request, state, progress?, result?}.
  static List<CallTaskItem> _tasksAfter(List<CallTaskItem> current, Iterable<Map<String, dynamic>> updates) {
    final list = [...current];
    for (final t in updates) {
      final id = (t['id'] ?? '').toString();
      if (id.isEmpty) continue;
      list.removeWhere((e) => e.id == id);
      final state = (t['state'] ?? '').toString();
      if (state == 'cancelled') continue;
      final running = const {'requested', 'running', 'question', 'cancelling'}.contains(state);
      final detail = switch (state) {
        'failed' || 'undelivered' => '没办成',
        _ => (t['progress'] ?? t['result']) as String?,
      };
      list.insert(
        0,
        CallTaskItem(id: id, title: (t['request'] ?? '').toString().trim(), running: running, detail: detail),
      );
    }
    return list;
  }
}
