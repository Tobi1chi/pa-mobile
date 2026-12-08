import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/net/backoff.dart';
import 'package:pa_mobile/protocol/frames.dart';
import 'package:pa_mobile/protocol/pair_uri.dart';

Map<String, dynamic> j(Frame f) => jsonDecode(f.encode()) as Map<String, dynamic>;

void main() {
  group('frame codec', () {
    test('hello encodes every field', () {
      final f = HelloFrame(
        token: 'test-token',
        device: const DeviceInfo(id: 'dev-1', name: '测试手机', platform: 'android'),
        lastSeq: 42,
      );
      expect(j(f), {
        't': 'hello',
        'v': 1,
        'token': 'test-token',
        'device': {'id': 'dev-1', 'name': '测试手机', 'platform': 'android'},
        'lastSeq': 42,
      });
    });

    test('message omits empty optionals and round-trips', () {
      const m = MessageFrame(clientId: 'c1', text: 'hi');
      expect(j(m), {'t': 'message', 'clientId': 'c1', 'text': 'hi'});
      const full = MessageFrame(
        clientId: 'c2',
        text: '看这个',
        attachments: [Attachment(id: 'f1', kind: 'image', mime: 'image/png', name: 'a.png', size: 10)],
        replyTo: 'k1',
        topic: 't1',
      );
      final back = Frame.decode(full.encode()) as MessageFrame;
      expect(back.attachments.single.id, 'f1');
      expect(back.replyTo, 'k1');
      expect(back.topic, 't1');
      // message attachments carry id/kind/mime/name only
      expect((j(full)['attachments'] as List).single, {'id': 'f1', 'kind': 'image', 'mime': 'image/png', 'name': 'a.png'});
    });

    test('action and ack', () {
      expect(j(const ActionFrame(clientId: 'c', key: 'k', buttonId: 'b')),
          {'t': 'action', 'clientId': 'c', 'key': 'k', 'buttonId': 'b'});
      expect(j(const AckFrame(7)), {'t': 'ack', 'seq': 7});
    });

    test('deliver decodes with defaults and buttons', () {
      final f = Frame.decode(jsonEncode({
        't': 'deliver',
        'seq': 3,
        'key': 'k3',
        'text': '**hi**',
        'kind': 'notice',
        'tier': 3,
        'buttons': [
          {'id': 'a', 'label': '同意', 'style': 'primary'},
          {'id': 'b', 'label': '不同意'},
          {'id': 'c', 'label': '删', 'style': 'danger'},
        ],
        'attachments': [
          {'id': 'f', 'kind': 'file', 'mime': 'application/pdf', 'size': 99}
        ],
        'at': '2026-01-01T00:00:00Z',
      })) as DeliverFrame;
      expect(f.seq, 3);
      expect(f.kind, DeliverKind.notice);
      expect(f.tier, 3);
      expect(f.buttons.map((b) => b.style), [ButtonTone.primary, ButtonTone.normal, ButtonTone.danger]);
      expect(f.attachments.single.size, 99);
      expect(Frame.decode(f.encode()), isA<DeliverFrame>());
    });

    test('deliver with unknown kind falls back to reply, tier clamps', () {
      final f = Frame.decode('{"t":"deliver","seq":1,"key":"k","text":"x","kind":"weird","tier":9,"at":""}')
          as DeliverFrame;
      expect(f.kind, DeliverKind.reply);
      expect(f.tier, 4);
    });

    test('approval without expiresAt (as the real host sends)', () {
      final f = Frame.decode(jsonEncode({
        't': 'approval',
        'seq': 5,
        'key': 'a1',
        'title': '发出？',
        'body': '正文',
        'buttons': [
          {'id': 'abcd1234.allow', 'label': '同意'}
        ],
        'at': '2026-01-01T00:00:00Z',
      })) as ApprovalFrame;
      expect(f.expiresAt, isNull);
      expect(f.buttons.single.id, 'abcd1234.allow');
    });

    test('approval-state values', () {
      for (final (wire, state) in [
        ('approved', ApprovalState.approved),
        ('rejected', ApprovalState.rejected),
        ('handled-elsewhere', ApprovalState.handledElsewhere),
        ('expired', ApprovalState.expired),
      ]) {
        final f = Frame.decode('{"t":"approval-state","seq":1,"key":"k","state":"$wire"}') as ApprovalStateFrame;
        expect(f.state, state);
        expect(j(f)['state'], wire);
      }
      expect(() => Frame.decode('{"t":"approval-state","seq":1,"key":"k","state":"nope"}'),
          throwsA(isA<FrameFormatException>()));
    });

    test('welcome, accepted, status, badge, error', () {
      final w = Frame.decode('{"t":"welcome","v":1,"agent":{"name":"测试","avatarUrl":"/pa-app/avatar?v=1"},"seq":12}')
          as WelcomeFrame;
      expect(w.hostSeq, 12);
      expect(w.agent.avatarUrl, '/pa-app/avatar?v=1');
      final a = Frame.decode('{"t":"accepted","clientId":"c","duplicate":true}') as AcceptedFrame;
      expect(a.duplicate, isTrue);
      final s = Frame.decode('{"t":"status","typing":true}') as StatusFrame;
      expect(s.typing, isTrue);
      expect(s.activity, isNull);
      expect((Frame.decode('{"t":"badge","waiting":2}') as BadgeFrame).waiting, 2);
      expect((Frame.decode('{"t":"error","code":"version","detail":"x"}') as ErrorFrame).code, 'version');
    });

    test('ping ts may be a number or a string and is echoed unchanged', () {
      final n = Frame.decode('{"t":"ping","ts":1700000000000}') as PingFrame;
      expect(j(PongFrame(n.ts))['ts'], 1700000000000);
      final s = Frame.decode('{"t":"ping","ts":"2026-01-01T00:00:00Z"}') as PingFrame;
      expect(j(PongFrame(s.ts))['ts'], '2026-01-01T00:00:00Z');
    });

    test('bad input', () {
      expect(() => Frame.decode('not json'), throwsA(isA<FrameFormatException>()));
      expect(() => Frame.decode('[1]'), throwsA(isA<FrameFormatException>()));
      expect(() => Frame.decode('{"x":1}'), throwsA(isA<FrameFormatException>()));
      expect(() => Frame.decode('{"t":"deliver","key":"k"}'), throwsA(isA<FrameFormatException>()));
      expect(Frame.decode('{"t":"future-thing","a":1}'), isA<UnknownFrame>());
    });
  });

  group('pairing link and URLs', () {
    test('parses pa-app://pair', () {
      final t = PairTarget.parse('pa-app://pair?host=https%3A%2F%2Fhost.example&code=ABCD-2345')!;
      expect(t.baseUrl.toString(), 'https://host.example');
      expect(t.code, 'ABCD-2345');
      expect(PairTarget.parse('https://host.example'), isNull);
      expect(PairTarget.parse('pa-app://pair?host=https://h.example'), isNull);
      expect(PairTarget.parse('pa-app://pair?host=ftp://h.example&code=1'), isNull);
    });

    test('normalizes base URLs', () {
      expect(normalizeBaseUrl('host.example/')!.toString(), 'https://host.example');
      expect(normalizeBaseUrl('http://10.0.2.2:8787')!.toString(), 'http://10.0.2.2:8787');
      expect(normalizeBaseUrl('https://h.example/prefix//')!.toString(), 'https://h.example/prefix');
      expect(normalizeBaseUrl(''), isNull);
      expect(normalizeBaseUrl('ws://x'), isNull);
    });

    test('ws and http urls keep the base prefix', () {
      final b = Uri.parse('https://h.example/p');
      expect(wsUrlFor(b).toString(), 'wss://h.example/p/pa-app/ws');
      expect(wsUrlFor(Uri.parse('http://10.0.2.2:8787')).toString(), 'ws://10.0.2.2:8787/pa-app/ws');
      expect(httpUrlFor(b, '/pa-app/pair').toString(), 'https://h.example/p/pa-app/pair');
    });

    test('avatarUrl may be relative with a query, or absolute', () {
      final b = Uri.parse('https://h.example');
      expect(resolveAvatarUrl(b, '/pa-app/avatar?v=3').toString(), 'https://h.example/pa-app/avatar?v=3');
      expect(resolveAvatarUrl(b, '').toString(), 'https://h.example/pa-app/avatar');
      expect(resolveAvatarUrl(b, 'https://cdn.example/a.png').toString(), 'https://cdn.example/a.png');
      final p = Uri.parse('https://h.example/p');
      expect(resolveAvatarUrl(p, '/pa-app/avatar').toString(), 'https://h.example/p/pa-app/avatar');
      expect(resolveAvatarUrl(p, '/p/pa-app/avatar').toString(), 'https://h.example/p/pa-app/avatar');
    });
  });

  test('backoff is 1, 2, 4 … 30 s and resets', () {
    final b = Backoff();
    expect([for (var i = 0; i < 8; i++) b.next().inSeconds], [1, 2, 4, 8, 16, 30, 30, 30]);
    b.reset();
    expect(b.next().inSeconds, 1);
  });
}
