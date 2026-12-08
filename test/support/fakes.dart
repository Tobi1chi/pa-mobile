import 'dart:async';
import 'dart:convert';

import 'package:pa_mobile/net/connection.dart';
import 'package:pa_mobile/net/ws_channel.dart';
import 'package:pa_mobile/protocol/frames.dart';

/// In-memory WebSocket: the test plays the host.
class FakeWs implements WsChannel {
  final _in = StreamController<String>();
  final List<Map<String, dynamic>> sent = [];
  int? _code;
  bool closedByClient = false;

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String text) {
    if (!_in.isClosed) sent.add(jsonDecode(text) as Map<String, dynamic>);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    closedByClient = true;
    _code ??= code ?? 1005;
    if (!_in.isClosed) await _in.close();
  }

  @override
  int? get closeCode => _code;

  @override
  String? get closeReason => null;

  void host(Frame f) => _in.add(f.encode());
  void hostRaw(String s) => _in.add(s);

  void hostClose(int code) {
    _code = code;
    _in.close();
  }

  List<String> get types => sent.map((m) => m['t'] as String).toList();
  List<Map<String, dynamic>> ofType(String t) => sent.where((m) => m['t'] == t).toList();
}

/// Connector that hands out FakeWs instances, or fails while [failing].
class FakeConnector {
  final List<FakeWs> sockets = [];
  final List<DateTime> attempts = [];
  bool failing = false;
  DateTime Function() now = DateTime.now;

  Future<WsChannel> call(Uri url) async {
    attempts.add(now());
    if (failing) throw StateError('unreachable');
    final ws = FakeWs();
    sockets.add(ws);
    return ws;
  }

  FakeWs get last => sockets.last;
}

/// Delegate with an in-memory "store".
class MemDelegate implements ConnectionDelegate {
  int seq = 0;
  final Map<String, SeqFrame> byKey = {};
  final List<ClientFrame> outbox = [];
  final List<ConnSnapshot> states = [];
  final List<Frame> ephemerals = [];
  WelcomeFrame? lastWelcome;
  int writes = 0;

  @override
  int get lastSeq => seq;

  @override
  Future<void> storeSeqFrame(SeqFrame frame) async {
    await Future<void>.delayed(Duration.zero);
    byKey[frame.key] = frame;
    if (frame.seq > seq) seq = frame.seq;
    writes++;
  }

  @override
  Future<void> hostSeqBehind(int hostSeq) async => seq = hostSeq;

  @override
  List<ClientFrame> pendingClientFrames() => List.of(outbox);

  @override
  Future<void> accepted(AcceptedFrame frame) async => outbox.removeWhere((f) => f.clientId == frame.clientId);

  @override
  void welcome(WelcomeFrame frame) => lastWelcome = frame;

  @override
  void ephemeral(Frame frame) => ephemerals.add(frame);

  @override
  void stateChanged(ConnSnapshot snapshot) => states.add(snapshot);
}

const testDevice = DeviceInfo(id: 'dev-test', name: '测试手机', platform: 'android');

WelcomeFrame welcome([int seq = 0]) =>
    WelcomeFrame(agent: const AgentInfo(name: '测试助手', avatarUrl: '/pa-app/avatar'), hostSeq: seq);

DeliverFrame deliver(int seq, String key, {String text = '你好', DeliverKind kind = DeliverKind.reply, int tier = 2}) =>
    DeliverFrame(seq: seq, key: key, text: text, kind: kind, tier: tier, at: DateTime.now().toUtc().toIso8601String());
