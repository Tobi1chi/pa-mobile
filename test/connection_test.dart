import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pa_mobile/net/connection.dart';
import 'package:pa_mobile/protocol/frames.dart';

import 'support/fakes.dart';

void main() {
  late FakeConnector connector;
  late MemDelegate delegate;

  Connection make() {
    connector = FakeConnector()..now = () => clock.now();
    delegate = MemDelegate();
    return Connection(
      config: ConnectionConfig(baseUrl: Uri.parse('https://host.example'), token: 'test-token', device: testDevice),
      delegate: delegate,
      connector: connector.call,
    );
  }

  test('sends hello with lastSeq right after connecting, online after welcome', () {
    fakeAsync((fa) {
      final c = make();
      delegate.seq = 17;
      c.start();
      fa.flushMicrotasks();
      expect(connector.sockets, hasLength(1));
      final hello = connector.last.sent.first;
      expect(hello['t'], 'hello');
      expect(hello['v'], 1);
      expect(hello['token'], 'test-token');
      expect(hello['lastSeq'], 17);
      expect((hello['device'] as Map)['id'], 'dev-test');
      expect(c.phase, ConnPhase.authenticating);

      connector.last.host(welcome(17));
      fa.flushMicrotasks();
      expect(c.phase, ConnPhase.online);
      expect(delegate.lastWelcome, isNotNull);
    });
  });

  test('acks cumulatively only after frames are written', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      final ws = connector.last;
      ws.host(welcome());
      ws.host(deliver(1, 'a'));
      ws.host(deliver(2, 'b'));
      ws.host(deliver(3, 'c'));
      fa.flushMicrotasks();
      // Writes are async (they wait a timer tick here): nothing acked yet.
      expect(ws.ofType('ack'), isEmpty);
      fa.elapse(const Duration(milliseconds: 1));
      expect(delegate.writes, 3);
      final acks = ws.ofType('ack');
      expect(acks.last['seq'], 3);
      // One ack for the burst, sent after the last write.
      expect(acks, hasLength(1));
      expect(c.isOnline, isTrue);
    });
  });

  test('resends unaccepted client frames after every welcome until accepted', () {
    fakeAsync((fa) {
      final c = make();
      const m = MessageFrame(clientId: 'cid-1', text: '离线时写的');
      delegate.outbox.add(m);
      c.start();
      fa.flushMicrotasks();
      expect(connector.last.ofType('message'), isEmpty, reason: 'nothing before welcome');
      connector.last.host(welcome());
      fa.flushMicrotasks();
      expect(connector.last.ofType('message').single['clientId'], 'cid-1');

      // Connection drops before accepted: resent with the same clientId.
      connector.last.hostClose(1006);
      fa.elapse(const Duration(seconds: 1));
      fa.flushMicrotasks();
      expect(connector.sockets, hasLength(2));
      connector.last.host(welcome());
      fa.flushMicrotasks();
      expect(connector.last.ofType('message').single['clientId'], 'cid-1');

      connector.last.host(const AcceptedFrame(clientId: 'cid-1'));
      fa.flushMicrotasks();
      expect(delegate.outbox, isEmpty);

      connector.last.hostClose(1006);
      fa.elapse(const Duration(seconds: 1));
      fa.flushMicrotasks();
      connector.last.host(welcome());
      fa.flushMicrotasks();
      expect(connector.last.ofType('message'), isEmpty);
    });
  });

  test('sendClientFrame goes out immediately only when online', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      c.sendClientFrame(const ActionFrame(clientId: 'x', key: 'k', buttonId: 'b'));
      expect(connector.last.ofType('action'), isEmpty);
      connector.last.host(welcome());
      fa.flushMicrotasks();
      c.sendClientFrame(const ActionFrame(clientId: 'y', key: 'k', buttonId: 'b'));
      expect(connector.last.ofType('action').single['clientId'], 'y');
    });
  });

  test('backoff 1, 2, 4, 8, 16, 30, 30 s while the host is unreachable; resets after welcome', () {
    fakeAsync((fa) {
      final c = make();
      connector.failing = true;
      final t0 = clock.now();
      c.start();
      fa.flushMicrotasks();
      fa.elapse(const Duration(seconds: 200));
      final gaps = <int>[];
      for (var i = 1; i < connector.attempts.length; i++) {
        gaps.add(connector.attempts[i].difference(connector.attempts[i - 1]).inSeconds);
      }
      expect(connector.attempts.first, t0);
      expect(gaps.take(7).toList(), [1, 2, 4, 8, 16, 30, 30]);
      expect(c.phase, ConnPhase.waiting);

      connector.failing = false;
      fa.elapse(const Duration(seconds: 30));
      fa.flushMicrotasks();
      connector.last.host(welcome());
      fa.flushMicrotasks();
      expect(c.isOnline, isTrue);

      // After a good session the next drop retries after 1 s again.
      final before = connector.attempts.length;
      connector.last.hostClose(1006);
      fa.flushMicrotasks();
      fa.elapse(const Duration(milliseconds: 999));
      expect(connector.attempts.length, before);
      fa.elapse(const Duration(milliseconds: 2));
      expect(connector.attempts.length, before + 1);
    });
  });

  test('pings after 25 s of silence and reconnects after 60 s', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      final ws = connector.last;
      ws.host(welcome());
      fa.flushMicrotasks();
      final pingsAfterWelcome = ws.ofType('ping').length; // one RTT probe
      fa.elapse(const Duration(seconds: 20));
      expect(ws.ofType('ping').length, pingsAfterWelcome);
      fa.elapse(const Duration(seconds: 10));
      expect(ws.ofType('ping').length, pingsAfterWelcome + 1);

      // Any frame resets the silence timer.
      ws.host(const PingFrame(123));
      fa.flushMicrotasks();
      expect(ws.ofType('pong').last['ts'], 123);

      fa.elapse(const Duration(seconds: 61));
      fa.flushMicrotasks();
      expect(ws.closedByClient, isTrue);
      expect(c.phase, anyOf(ConnPhase.waiting, ConnPhase.connecting, ConnPhase.authenticating));
      fa.elapse(const Duration(seconds: 2));
      expect(connector.sockets.length, 2);
    });
  });

  test('measures rtt from pong', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      final ws = connector.last;
      ws.host(welcome());
      fa.flushMicrotasks();
      final ping = ws.ofType('ping').last;
      fa.elapse(const Duration(milliseconds: 40));
      ws.host(PongFrame(ping['ts']));
      fa.flushMicrotasks();
      expect(c.snapshot.rtt, const Duration(milliseconds: 40));
    });
  });

  for (final (code, reason) in [
    (4401, StopReason.unauthorized),
    (4409, StopReason.replaced),
    (4426, StopReason.version),
  ]) {
    test('close $code stops without retrying', () {
      fakeAsync((fa) {
        final c = make();
        c.start();
        fa.flushMicrotasks();
        connector.last.host(const ErrorFrame(code: 'x', detail: 'y'));
        connector.last.hostClose(code);
        fa.flushMicrotasks();
        expect(c.phase, ConnPhase.stopped);
        expect(c.snapshot.stopReason, reason);
        fa.elapse(const Duration(minutes: 5));
        expect(connector.sockets, hasLength(1));
      });
    });
  }

  test('close 4400 and other codes reconnect with backoff', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      connector.last.hostClose(4400);
      fa.flushMicrotasks();
      expect(c.phase, ConnPhase.waiting);
      fa.elapse(const Duration(seconds: 1));
      expect(connector.sockets, hasLength(2));
    });
  });

  test('welcome.seq below lastSeq lowers lastSeq', () {
    fakeAsync((fa) {
      final c = make();
      delegate.seq = 50;
      c.start();
      fa.flushMicrotasks();
      connector.last.host(welcome(10));
      fa.flushMicrotasks();
      expect(delegate.seq, 10);
    });
  });

  test('status and badge go to the delegate; garbage is ignored', () {
    fakeAsync((fa) {
      final c = make();
      c.start();
      fa.flushMicrotasks();
      connector.last.host(welcome());
      connector.last.hostRaw('{broken');
      connector.last.host(const StatusFrame(typing: true));
      connector.last.host(const BadgeFrame(2));
      fa.flushMicrotasks();
      expect(delegate.ephemerals.whereType<StatusFrame>().single.typing, isTrue);
      expect(delegate.ephemerals.whereType<BadgeFrame>().single.waiting, 2);
      expect(c.isOnline, isTrue);
    });
  });

  test('retryNow skips the backoff wait', () {
    fakeAsync((fa) {
      final c = make();
      connector.failing = true;
      c.start();
      fa.flushMicrotasks();
      fa.elapse(const Duration(seconds: 8)); // now waiting 8 s
      final n = connector.attempts.length;
      connector.failing = false;
      c.retryNow();
      fa.flushMicrotasks();
      expect(connector.attempts.length, n + 1);
    });
  });
}
