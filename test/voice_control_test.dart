import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/media/call_media.dart';
import 'package:pa_mobile/media/pa_remote_call_port.dart';

CallMediaSnapshot apply(CallMediaSnapshot s, Map<String, dynamic> j) => PaRemoteCallMediaPort.reduceVoiceControl(s, j)!;

void main() {
  const connecting = CallMediaSnapshot(phase: CallPhase.connecting);

  test('hello.ok goes live and restores tasks and captions', () {
    final s = apply(connecting, {
      'type': 'hello.ok',
      'resumeToken': 'r1',
      'epoch': 2,
      'tasks': [
        {'id': 't1', 'revision': 1, 'request': '订周六的位子', 'state': 'running', 'at': '2026-01-01T00:00:00Z'},
      ],
      'captions': [
        {'role': 'assistant', 'id': 'a', 'text': '我在。', 'final': true},
      ],
    });
    expect(s.phase, CallPhase.live);
    expect(s.resumeToken, 'r1');
    expect(s.tasks.single.title, '订周六的位子');
    expect(s.tasks.single.running, isTrue);
    expect(s.assistantCaption, '我在。');
  });

  test('captions and floor follow pa-voice message shapes', () {
    var s = apply(connecting, {'type': 'caption', 'role': 'assistant', 'id': 'a', 'text': '好呀', 'final': false});
    expect(s.assistantCaption, '好呀');
    s = apply(s, {'type': 'state', 'connection': 'live', 'floor': 'assistant'});
    expect(s.speaker, CallSpeakerMode.assistantSpeaking);
    s = apply(s, {'type': 'caption', 'role': 'user', 'id': 'u', 'text': '等一下', 'final': false});
    expect(s.userCaption, '等一下');
    expect(s.speaker, CallSpeakerMode.userSpeaking);
    s = apply(s, {'type': 'state', 'connection': 'live', 'floor': 'quiet'});
    expect(s.speaker, CallSpeakerMode.listening);
    s = apply(s, {'type': 'state', 'connection': 'ended', 'floor': 'quiet'});
    expect(s.phase, CallPhase.ended);
  });

  test('task updates replace by id and drop cancelled ones', () {
    var s = apply(connecting, {
      'type': 'task',
      'task': {'id': 't1', 'request': '查天气', 'state': 'running', 'progress': '在查'},
    });
    expect(s.tasks.single.detail, '在查');
    s = apply(s, {
      'type': 'task',
      'task': {'id': 't1', 'request': '查天气', 'state': 'ready', 'result': '晴'},
    });
    expect(s.tasks.single.running, isFalse);
    expect(s.tasks.single.detail, '晴');
    s = apply(s, {
      'type': 'task',
      'task': {'id': 't1', 'request': '查天气', 'state': 'cancelled'},
    });
    expect(s.tasks, isEmpty);
  });

  test('host-side playback messages are ignored', () {
    expect(PaRemoteCallMediaPort.reduceVoiceControl(connecting, {'type': 'flush', 'epoch': 3}), isNull);
    expect(PaRemoteCallMediaPort.reduceVoiceControl(connecting, {'type': 'output.start'}), isNull);
  });
}
