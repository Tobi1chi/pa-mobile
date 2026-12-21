// A development stand-in for pa-imgateway-app: implements protocol v1 on a
// local port with synthetic data only. Used by `dart run tool/mock_host.dart`
// and in-process by test/integration_test.dart.
//
// Mirrors the real adapter's choices (pa-imgateway/app/docs/protocol-notes.md):
// 8-char case-insensitive pairing codes, relative avatarUrl, no expiresAt on
// approvals, approval button ids with an 8-char prefix, synthesized
// approval-state, `status` with typing only, long text split into key#2…,
// 4400 for unknown / repeated / binary frames, 4409 without an error frame,
// hello.lastSeq treated as a cumulative ack.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:pa_mobile/protocol/frames.dart';

import 'avatar_png.dart';

class MockHostOptions {
  MockHostOptions({
    this.bindAddress = '127.0.0.1',
    this.port = 8787,
    this.publicBase,
    this.agentName = '猫猫',
    this.fixedCode,
    this.autoScenario = true,
    this.ackTimeout = const Duration(seconds: 10),
    this.helloTimeout = const Duration(seconds: 10),
    this.pingAfter = const Duration(seconds: 25),
    this.deadAfter = const Duration(seconds: 60),
    this.typingTimeout = const Duration(seconds: 6),
    this.scenarioStep = const Duration(milliseconds: 900),
    this.replyDelay = const Duration(milliseconds: 800),
    this.splitAt = 16000,
    this.maxUpload = 50 * 1024 * 1024,
    this.log,
  });

  final String bindAddress;
  final int port;

  /// Base URL written into the pairing link (e.g. http://10.0.2.2:8787 for
  /// the Android emulator). Defaults to `http://<bind>:<port>`.
  final String? publicBase;
  final String agentName;

  /// Use this pairing code instead of a random one (tests).
  final String? fixedCode;

  /// Play the opening scenario on a device's first welcome.
  final bool autoScenario;
  final Duration ackTimeout;
  final Duration helloTimeout;
  final Duration pingAfter;
  final Duration deadAfter;
  final Duration typingTimeout;
  final Duration scenarioStep;
  final Duration replyDelay;

  /// Deliver text longer than this (UTF-16 units) is split into key, key#2…
  final int splitAt;
  final int maxUpload;
  final void Function(String)? log;
}

const _codeAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; // no 0/O/1/I

String normalizePairCode(String raw) => raw.toUpperCase().replaceAll(RegExp(r'[\s\-]'), '');

class _PairCode {
  _PairCode(this.code, this.expires);
  final String code;
  final DateTime expires;
  bool used = false;
}

class _StoredFile {
  _StoredFile(this.bytes, this.mime, this.name, this.owner);
  final Uint8List bytes;
  final String mime;
  final String? name;
  final String owner;
}

class _LoggedFrame {
  _LoggedFrame(this.frame);
  final SeqFrame frame;
  bool withdrawn = false;
  Timer? ackTimer;
}

class _Approval {
  _Approval(this.key, this.prefix);
  final String key;
  final String prefix;
  ApprovalState? state;
}

class _Device {
  _Device(this.id, this.name);
  final String id;
  String name;
  int seq = 0;
  int acked = 0;
  final List<_LoggedFrame> log = [];
  final Set<String> seenClientIds = {};
  WebSocket? socket;
  bool scenarioPlayed = false;
  final Map<String, _Approval> approvals = {};
  Timer? typingTimer;
  int get waiting => approvals.values.where((a) => a.state == null).length;
}

class MockHost {
  MockHost(this.options);

  final MockHostOptions options;
  HttpServer? _server;
  final Random _rnd = Random.secure();
  final List<_PairCode> _codes = [];
  final List<DateTime> _pairFailures = [];
  final Map<String, String> _tokens = {}; // token -> deviceId
  final Map<String, _Device> _devices = {};
  final Map<String, _StoredFile> _files = {};
  int _keyCounter = 0;
  Uint8List? _avatar;

  int get port => _server?.port ?? options.port;
  String get publicBase => options.publicBase ?? 'http://${options.bindAddress}:$port';
  static const avatarPath = '/pa-app/avatar?v=1';

  /// Frames the host had to withdraw (no live connection / no ack in time).
  final List<SeqFrame> withdrawn = [];

  void _log(String s) => options.log?.call(s);

  Future<void> start() async {
    _avatar = buildAvatarPng();
    _server = await HttpServer.bind(options.bindAddress, options.port);
    _server!.listen(_handle);
  }

  Future<void> stop() async {
    for (final d in _devices.values) {
      d.typingTimer?.cancel();
      final socket = d.socket;
      d.socket = null;
      await socket?.close(1001);
      for (final f in d.log) {
        f.ackTimer?.cancel();
      }
    }
    await _server?.close(force: true);
  }

  // ---- pairing -----------------------------------------------------------

  /// Creates a fresh one-time code (5 minutes) and returns it.
  String newPairCode() {
    final code = normalizePairCode(
        options.fixedCode ?? List.generate(8, (_) => _codeAlphabet[_rnd.nextInt(_codeAlphabet.length)]).join());
    _codes.removeWhere((c) => c.code == code);
    _codes.add(_PairCode(code, DateTime.now().add(const Duration(minutes: 5))));
    return code;
  }

  String pairLink(String code) =>
      'pa-app://pair?host=${Uri.encodeComponent(publicBase)}&code=${Uri.encodeComponent(code)}';

  /// Revokes all tokens of a device and closes it with 4401.
  Future<void> unpair(String deviceId) async {
    _tokens.removeWhere((_, d) => d == deviceId);
    final d = _devices.remove(deviceId);
    final ws = d?.socket;
    if (ws != null) {
      _sendRaw(ws, const ErrorFrame(code: 'unauthorized', detail: 'unpaired'));
      await ws.close(CloseCodes.unauthorized, 'unpaired');
    }
  }

  List<String> get deviceIds => _devices.keys.toList();

  /// Drops the device's connection as a network hiccup would (no error frame).
  Future<void> drop(String deviceId) async => _devices[deviceId]?.socket?.close(1001, 'going away');

  bool isOnline(String deviceId) => _devices[deviceId]?.socket != null;

  // ---- HTTP --------------------------------------------------------------

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    try {
      if (path == '/pa-app/ws') return await _upgrade(req);
      if (path == '/pa-app/pair' && req.method == 'POST') return await _pair(req);
      final dev = _authDevice(req);
      if (dev == null) return _json(req, 401, {'error': 'unauthorized'});
      if (path == '/pa-app/files' && req.method == 'POST') return await _upload(req, dev);
      if (path.startsWith('/pa-app/files/') && req.method == 'GET') {
        final f = _files[Uri.decodeComponent(path.substring('/pa-app/files/'.length))];
        if (f == null || f.owner != dev) return _json(req, 404, {'error': 'not-found'});
        req.response.headers.contentType = ContentType.parse(f.mime);
        req.response.add(f.bytes);
        return await req.response.close();
      }
      if (path == '/pa-app/avatar' && req.method == 'GET') {
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.add(_avatar!);
        return await req.response.close();
      }
      _json(req, 404, {'error': 'not-found'});
    } catch (e) {
      _log('http error: $e');
      try {
        _json(req, 500, {'error': 'internal'});
      } catch (_) {}
    }
  }

  String? _authDevice(HttpRequest req) {
    final h = req.headers.value(HttpHeaders.authorizationHeader);
    if (h == null || !h.startsWith('Bearer ')) return null;
    return _tokens[h.substring(7)];
  }

  void _json(HttpRequest req, int status, Object body) {
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(body));
    req.response.close();
  }

  Future<void> _pair(HttpRequest req) async {
    final now = DateTime.now();
    _pairFailures.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    if (_pairFailures.length >= 10) return _json(req, 429, {'error': 'too-many'});
    final String code;
    final DeviceInfo device;
    try {
      final body = jsonDecode(await utf8.decodeStream(req)) as Map<String, dynamic>;
      code = normalizePairCode(body['code'] as String);
      device = DeviceInfo.fromJson((body['device'] as Map).cast<String, dynamic>());
    } catch (_) {
      return _json(req, 400, {'error': 'bad-request'});
    }
    final pc = _codes.where((c) => c.code == code).firstOrNull;
    if (pc == null || pc.used) {
      _pairFailures.add(now);
      return _json(req, 404, {'error': 'not-found'});
    }
    if (now.isAfter(pc.expires)) return _json(req, 410, {'error': 'expired'});
    pc.used = true;
    final token = base64Url.encode(List.generate(32, (_) => _rnd.nextInt(256))).replaceAll('=', '');
    _tokens.removeWhere((_, d) => d == device.id);
    _tokens[token] = device.id;
    _devices.putIfAbsent(device.id, () => _Device(device.id, device.name)).name = device.name;
    _log('paired device "${device.name}" (${device.platform})');
    _json(req, 200, {
      'token': token,
      'agent': {'name': options.agentName, 'avatarUrl': avatarPath},
    });
  }

  Future<void> _upload(HttpRequest req, String owner) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > options.maxUpload) return _json(req, 413, {'error': 'too-large'});
    }
    final id = 'f${_files.length + 1}-${_rnd.nextInt(1 << 30).toRadixString(36)}';
    final rawName = req.headers.value('x-file-name');
    String? name;
    if (rawName != null) {
      try {
        name = Uri.decodeComponent(rawName);
      } catch (_) {
        name = rawName;
      }
    }
    final mime = req.headers.contentType?.mimeType ?? 'application/octet-stream';
    _files[id] = _StoredFile(builder.takeBytes(), mime, name, owner);
    _log('file $id stored (${_files[id]!.bytes.length} bytes, $mime)');
    _json(req, 200, {'id': id});
  }

  // ---- WebSocket ---------------------------------------------------------

  Future<void> _fail(WebSocket ws, int code, String errCode, String detail) async {
    _sendRaw(ws, ErrorFrame(code: errCode, detail: detail));
    await ws.close(code, errCode);
  }

  Future<void> _upgrade(HttpRequest req) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      return _json(req, 400, {'error': 'upgrade required'});
    }
    final ws = await WebSocketTransformer.upgrade(req);
    _Device? device;
    var lastRx = DateTime.now();
    var lastPing = DateTime.fromMillisecondsSinceEpoch(0);
    final helloTimer = Timer(options.helloTimeout, () {
      if (device == null) _fail(ws, CloseCodes.unauthorized, 'unauthorized', 'no hello');
    });
    final heartbeat = Timer.periodic(const Duration(seconds: 1), (_) {
      final now = DateTime.now();
      final silent = now.difference(lastRx);
      if (silent >= options.deadAfter) {
        ws.close(1001, 'timeout');
      } else if (silent >= options.pingAfter && now.difference(lastPing) >= options.pingAfter) {
        lastPing = now;
        _sendRaw(ws, PingFrame(now.millisecondsSinceEpoch)); // numeric ts, like the real host may
      }
    });

    ws.listen((raw) async {
      lastRx = DateTime.now();
      if (raw is! String) return _fail(ws, CloseCodes.badFrame, 'bad-frame', 'binary frame');
      final Frame f;
      try {
        f = Frame.decode(raw);
      } on FrameFormatException catch (e) {
        return _fail(ws, CloseCodes.badFrame, 'bad-frame', e.message);
      }
      if (device == null) {
        if (f is! HelloFrame) return _fail(ws, CloseCodes.unauthorized, 'unauthorized', 'hello first');
        if (f.v != protocolVersion) return _fail(ws, CloseCodes.version, 'version', 'v${f.v} not supported');
        final devId = _tokens[f.token];
        if (devId == null || devId != f.device.id) {
          return _fail(ws, CloseCodes.unauthorized, 'unauthorized', 'bad token');
        }
        helloTimer.cancel();
        final d = _devices[devId]!;
        device = d;
        final old = d.socket;
        d.socket = ws;
        if (old != null) {
          _log('device "${d.name}" reconnected; closing older connection with 4409');
          await old.close(CloseCodes.replaced, 'replaced'); // no error frame for 4409
        }
        _log('device "${d.name}" online (lastSeq ${f.lastSeq})');
        // hello.lastSeq doubles as a cumulative ack; a phone ahead of us
        // (host state was wiped) lifts our counter.
        _ack(d, f.lastSeq);
        if (f.lastSeq > d.seq) d.seq = f.lastSeq;
        _sendRaw(ws, WelcomeFrame(agent: AgentInfo(name: options.agentName, avatarUrl: avatarPath), hostSeq: d.seq));
        for (final lf in d.log) {
          if (!lf.withdrawn && lf.frame.seq > f.lastSeq) _sendRaw(ws, lf.frame);
        }
        sendEphemeral(d.id, BadgeFrame(d.waiting));
        if (options.autoScenario && !d.scenarioPlayed) {
          d.scenarioPlayed = true;
          unawaited(playOpening(d.id));
        }
        return;
      }
      // A ping can already be queued when the socket is replaced (4409) or stopped.
      if (identical(device!.socket, ws)) await _onFrame(device!, ws, f);
    }, onDone: () {
      helloTimer.cancel();
      heartbeat.cancel();
      final d = device;
      if (d != null && identical(d.socket, ws)) {
        d.socket = null;
        _log('device "${d.name}" offline (${ws.closeCode})');
      }
    });
  }

  void _sendRaw(WebSocket ws, Frame f) {
    if (ws.readyState == WebSocket.open) ws.add(f.encode());
  }

  void _ack(_Device d, int seq) {
    if (seq > d.acked) d.acked = seq;
    for (final lf in d.log) {
      if (lf.frame.seq <= seq) lf.ackTimer?.cancel();
    }
    d.log.removeWhere((lf) => lf.frame.seq <= seq);
  }

  Future<void> _onFrame(_Device d, WebSocket ws, Frame f) async {
    switch (f) {
      case PingFrame():
        _sendRaw(ws, PongFrame(f.ts));
      case PongFrame():
        break;
      case AckFrame():
        _ack(d, f.ackSeq);
      case MessageFrame():
        final dup = !d.seenClientIds.add(f.clientId);
        _sendRaw(ws, AcceptedFrame(clientId: f.clientId, duplicate: dup));
        if (dup) return;
        if (f.text.trim().isEmpty && f.attachments.isEmpty) return; // accepted, then dropped
        _log('message from "${d.name}": ${f.text.length} chars, ${f.attachments.length} attachment(s)');
        unawaited(_replyTo(d, f));
      case ActionFrame():
        final dup = !d.seenClientIds.add(f.clientId);
        _sendRaw(ws, AcceptedFrame(clientId: f.clientId, duplicate: dup));
        if (!dup) {
          _log('action on ${f.key}: ${f.buttonId}');
          unawaited(_onAction(d, f));
        }
      default:
        // Unknown types and a second hello are bad frames.
        await _fail(ws, CloseCodes.badFrame, 'bad-frame', 'unexpected ${f.type}');
    }
  }

  // ---- outbound (adapter.send) --------------------------------------------

  String _key(String prefix) => '$prefix-${++_keyCounter}-${_rnd.nextInt(1 << 20).toRadixString(36)}';
  String _now() => DateTime.now().toUtc().toIso8601String();

  /// Like `adapter.send()`: withdraws immediately if the device is offline,
  /// and withdraws after [MockHostOptions.ackTimeout] without an ack.
  bool send(String deviceId, SeqFrame Function(int seq) build) {
    final d = _devices[deviceId];
    if (d == null) return false;
    final ws = d.socket;
    if (ws == null || ws.readyState != WebSocket.open) {
      _log('device offline: frame not written (the gateway would use a fallback channel)');
      withdrawn.add(build(0));
      return false;
    }
    final frame = build(++d.seq);
    final lf = _LoggedFrame(frame);
    d.log.add(lf);
    _sendRaw(ws, frame);
    lf.ackTimer = Timer(options.ackTimeout, () {
      if (d.acked < frame.seq) {
        lf.withdrawn = true;
        withdrawn.add(frame);
        _log('no ack for seq ${frame.seq} in time: withdrawn');
      }
    });
    return true;
  }

  /// Sends a deliver, split into key, key#2, … when the text is long.
  /// Buttons and attachments ride on the first part.
  void sendDeliver(String deviceId, {
    required String key,
    required String text,
    required DeliverKind kind,
    required int tier,
    List<FrameButton> buttons = const [],
    String? replyTo,
  }) {
    final parts = <String>[];
    for (var i = 0; i < text.length; i += options.splitAt) {
      parts.add(text.substring(i, min(text.length, i + options.splitAt)));
    }
    if (parts.isEmpty) parts.add('');
    final at = _now();
    for (var i = 0; i < parts.length; i++) {
      send(deviceId, (seq) => DeliverFrame(
            seq: seq,
            key: i == 0 ? key : '$key#${i + 1}',
            text: parts[i],
            kind: kind,
            tier: tier,
            at: at,
            buttons: i == 0 ? buttons : const [],
            replyTo: replyTo,
          ));
    }
  }

  void sendEphemeral(String deviceId, Frame f) {
    final ws = _devices[deviceId]?.socket;
    if (ws != null) _sendRaw(ws, f);
  }

  /// The real host only sends `typing`; it goes false after 6 s or a reply.
  void setTyping(String deviceId, bool on) {
    final d = _devices[deviceId];
    if (d == null) return;
    d.typingTimer?.cancel();
    sendEphemeral(deviceId, StatusFrame(typing: on));
    if (on) d.typingTimer = Timer(options.typingTimeout, () => sendEphemeral(deviceId, const StatusFrame()));
  }

  /// `activity` is in the protocol but the real host has no source for it
  /// yet; this is only for exercising the status line.
  void setActivity(String deviceId, String? activity) =>
      sendEphemeral(deviceId, StatusFrame(activity: activity));

  // ---- scripted content (synthetic) ----------------------------------------

  Future<void> _pause([int steps = 1]) => Future.delayed(options.scenarioStep * steps);

  /// She speaks first: a briefing, a pinned approval, a notice.
  Future<void> playOpening(String deviceId) async {
    setTyping(deviceId, true);
    await _pause();
    sendBriefing(deviceId);
    await _pause();
    sendApproval(deviceId);
    await _pause();
    sendNotice(deviceId, tier: 2);
    setTyping(deviceId, false);
  }

  void sendBriefing(String deviceId) => sendDeliver(
        deviceId,
        key: _key('brief'),
        kind: DeliverKind.briefing,
        tier: 1,
        text: '早。有两件事：\n\n1. 示例活动的报名回信写好了，**等你点头**（钉在上面）\n'
            '2. 高铁查到了：周五 **15:12** 二等座还有 23 张',
      );

  void sendApproval(String deviceId) {
    final d = _devices[deviceId];
    if (d == null) return;
    final key = _key('appr');
    final prefix = List.generate(8, (_) => _rnd.nextInt(16).toRadixString(16)).join();
    d.approvals[key] = _Approval(key, prefix);
    send(deviceId, (seq) => ApprovalFrame(
          seq: seq,
          key: key,
          title: '发出回示例活动的报名邮件？',
          body: '**致** events@example.com\n**主题** Re: 示例 Meetup 报名\n\n'
              '您好，\n\n感谢审核。补充报名信息如下：\n\n公司：示例公司\n职位：示例职位\n\n'
              '期待参加周六 14:00 的活动。\n\n祝好\n\n---\n28 分钟内没回就先不发。',
          buttons: [
            FrameButton(id: '$prefix.allow', label: '同意', style: ButtonTone.primary),
            FrameButton(id: '$prefix.reject', label: '不同意'),
            FrameButton(id: '$prefix.revise', label: '要改'),
          ],
          at: _now(),
        ));
    sendEphemeral(deviceId, BadgeFrame(d.waiting));
  }

  void sendNotice(String deviceId, {required int tier, String? text, List<FrameButton>? buttons}) => sendDeliver(
        deviceId,
        key: _key('note'),
        kind: DeliverKind.notice,
        tier: tier,
        text: text ??
            switch (tier) {
              4 => '航班取消了，要你马上选一班\n\n示例航班 今晚 19:40 已取消。改签：今晚 21:05（剩 4 座）或明早 7:30。',
              3 => '这件事要你拍板：示例会议改到明天 10:00 了，要我替你回「可以」吗？',
              _ => '高铁查到了：周五 15:12 二等座还有 23 张。要现在买吗？',
            },
        buttons: buttons ??
            switch (tier) {
              4 => const [
                  FrameButton(id: 'tonight', label: '今晚 21:05', style: ButtonTone.primary),
                  FrameButton(id: 'tomorrow', label: '明早 7:30'),
                ],
              3 => const [
                  FrameButton(id: 'yes', label: '回可以', style: ButtonTone.primary),
                  FrameButton(id: 'no', label: '先别回'),
                ],
              _ => const [
                  FrameButton(id: 'buy', label: '买吧'),
                  FrameButton(id: 'wait', label: '票先别买，开完会再说'),
                ],
            },
      );

  void sendReply(String deviceId, String text, {String? replyTo}) {
    _devices[deviceId]?.typingTimer?.cancel();
    sendDeliver(deviceId, key: _key('reply'), kind: DeliverKind.reply, tier: 2, text: text, replyTo: replyTo);
    sendEphemeral(deviceId, const StatusFrame());
  }

  /// A long synthetic reply that gets split into several deliver frames.
  void sendLong(String deviceId) {
    final para = '这是一段很长的模拟文字，用来检查拆分后的消息能不能连成一串显示。';
    final buf = StringBuffer('**长消息开始**\n\n');
    while (buf.length < options.splitAt * 2 + 100) {
      buf.write(para);
    }
    buf.write('\n\n**长消息结束**');
    sendDeliver(deviceId, key: _key('long'), kind: DeliverKind.notice, tier: 2, text: buf.toString(), buttons: const [
      FrameButton(id: 'read', label: '看完了'),
    ]);
  }

  Future<void> _replyTo(_Device d, MessageFrame m) async {
    setTyping(d.id, true);
    await Future.delayed(options.replyDelay);
    final parts = <String>[];
    if (m.text.trim().isNotEmpty) parts.add('收到：「${m.text.trim()}」');
    if (m.attachments.isNotEmpty) {
      parts.add('还有 ${m.attachments.length} 个附件（${m.attachments.map((a) => a.kind).join('、')}）');
    }
    sendReply(d.id, '${parts.join('，')}。这是模拟主机的回话。', replyTo: m.replyTo);
  }

  Future<void> _onAction(_Device d, ActionFrame a) async {
    final ap = d.approvals[a.key];
    if (ap != null) {
      if (ap.state == ApprovalState.expired) {
        // Tapped after it expired: re-assert expired.
        send(d.id, (seq) => ApprovalStateFrame(seq: seq, key: a.key, state: ApprovalState.expired));
        return;
      }
      if (ap.state != null) return;
      final verb = a.buttonId.contains('.') ? a.buttonId.substring(a.buttonId.indexOf('.') + 1) : a.buttonId;
      ap.state = verb == 'allow' ? ApprovalState.approved : ApprovalState.rejected;
      send(d.id, (seq) => ApprovalStateFrame(seq: seq, key: a.key, state: ap.state!));
      sendEphemeral(d.id, BadgeFrame(d.waiting));
      setTyping(d.id, true);
      await Future.delayed(options.replyDelay);
      sendReply(d.id, switch (verb) {
        'allow' => '好，邮件已经发出去了。',
        'revise' => '好，你说要改哪里？',
        _ => '没发。',
      });
      return;
    }
    setTyping(d.id, true);
    await Future.delayed(options.replyDelay);
    sendReply(d.id, '好，按「${a.buttonId}」办。', replyTo: a.key);
  }

  _Approval? _firstOpen(_Device d) => d.approvals.values.where((a) => a.state == null).firstOrNull;

  /// The approval was handled on the web: state + a notice with the result.
  void resolveElsewhere(String deviceId) => _finish(deviceId, ApprovalState.handledElsewhere, '这件事你已经在网页上处理了。');

  /// The approval timed out on the gateway.
  void expire(String deviceId) => _finish(deviceId, ApprovalState.expired, '28 分钟内没回，邮件先不发了。');

  void _finish(String deviceId, ApprovalState state, String text) {
    final d = _devices[deviceId];
    if (d == null) return;
    final ap = _firstOpen(d);
    if (ap == null) return;
    ap.state = state;
    send(deviceId, (seq) => ApprovalStateFrame(seq: seq, key: ap.key, state: state));
    sendDeliver(deviceId,
        key: 'approval:${ap.key}:result:${approvalStateToWire(state)}', kind: DeliverKind.notice, tier: 2, text: text);
    sendEphemeral(deviceId, BadgeFrame(d.waiting));
  }

  /// Answered by text on another channel: the real host can't tell the
  /// phone, so nothing is sent. The app needs its manual dismiss.
  void answeredByText(String deviceId) {
    final d = _devices[deviceId];
    if (d == null) return;
    final ap = _firstOpen(d);
    if (ap == null) return;
    d.approvals.remove(ap.key);
    sendEphemeral(deviceId, BadgeFrame(d.waiting));
  }
}
