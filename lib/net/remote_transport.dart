// Multi-path zero-trust remote transport for pa-mobile (GT-08 / GT-09):
//   L0 LAN Direct (pinned-TLS WSS -> /pa-remote/noise)
//   L2 Zero-Knowledge Relay fallback (WSS -> /room/<roomId>?role=peer)
// Both paths run Noise_IK_25519_ChaChaPoly_SHA256 bound to the pinned host public key.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/pair_uri.dart';
import '../util/uuid.dart';
import 'noise_ik.dart';
import 'ws_channel.dart';

class TunneledHttpResponse {
  const TunneledHttpResponse({required this.status, required this.headers, required this.body});
  final int status;
  final Map<String, String> headers;
  final Uint8List body;

  String get bodyText => utf8.decode(body);
}

/// One authenticated Noise IK control-plane tunnel (over LAN WSS or Zero-Knowledge Relay).
class RemoteTunnel {
  RemoteTunnel._(
    this._ws,
    this._noise,
    this._relayFramed, {
    required this.transportPath,
    required Stream<dynamic> incoming,
  }) {
    _sub = incoming.listen(
      _onWireMessage,
      onDone: _onDone,
      onError: (_) => _onDone(),
      cancelOnError: false,
    );
  }

  /// Native Hub paths also include `iroh-direct` and `iroh-relay`.
  String transportPath;
  /// A view of the platform-owned channel. Closing the view never closes
  /// the service's connection or creates a second WebSocket.
  RemoteTunnel.native({
    required this.transportPath,
    required Future<void> Function(String) send,
    required Stream<String> incoming,
  })  : _ws = null,
        _noise = null,
        _relayFramed = false,
        _nativeSend = send {
    _sub = incoming.listen(_onWireMessage, onDone: _onDone);
  }

  Future<void> Function(String)? _nativeSend;
  final WebSocket? _ws;
  final NoiseSession? _noise;
  final bool _relayFramed;
  StreamSubscription<dynamic>? _sub;
  bool _closed = false;

  final _pendingHttp = <String, Completer<TunneledHttpResponse>>{};
  final _media = StreamController<Map<String,dynamic>>.broadcast();
  Stream<Map<String,dynamic>> get media => _media.stream;
  void sendMedia(Map<String,dynamic> envelope) => _sendEnvelope(envelope);
  final _wsStreams = <String, _TunneledWsChannel>{};
  final _closedController = StreamController<void>.broadcast();

  bool get isClosed => _closed;
  Stream<void> get onClosed => _closedController.stream;

  /// Connects to [endpoint], preferring L0 LAN direct (with TLS fingerprint pinning)
  /// and automatically falling back to L2 zero-knowledge relay if LAN is unreachable.
  static Future<RemoteTunnel> connect({
    required RemoteEndpoint endpoint,
    required String deviceId,
    X25519Keypair? clientKeypair,
    Duration lanTimeout = const Duration(seconds: 4),
    Duration relayTimeout = const Duration(seconds: 10),
  }) async {
    Object? lastError;
    if (endpoint.lanUrl != null) {
      try {
        return await _connectLan(endpoint, deviceId, clientKeypair, lanTimeout);
      } catch (e) {
        lastError = e;
      }
    }
    if (endpoint.relayUrl != null && endpoint.roomId != null && endpoint.roomId!.isNotEmpty) {
      return await _connectRelay(endpoint, deviceId, clientKeypair, relayTimeout);
    }
    throw lastError ?? const SocketException('no reachable pa-remote endpoint');
  }

  static Future<WebSocket> _dial(Uri uri, HttpClient client, Duration timeout,
      {Map<String, dynamic>? headers}) async {
    var expired = false;
    try {
      return await WebSocket.connect(uri.toString(), customClient: client, headers: headers)
          .then((socket) {
        if (expired) unawaited(socket.close());
        return socket;
      }).timeout(timeout, onTimeout: () {
        expired = true;
        throw TimeoutException('remote connect', timeout);
      });
    } finally {
      // The upgraded socket is detached from HttpClient.
      client.close(force: expired);
    }
  }

  static Future<RemoteTunnel> _connectLan(
    RemoteEndpoint endpoint,
    String deviceId,
    X25519Keypair? clientKeypair,
    Duration timeout,
  ) async {
    final lan = endpoint.lanUrl!;
    final wsUri = lan.replace(
      scheme: lan.scheme == 'https' ? 'wss' : 'ws',
      path: '${lan.path}/pa-remote/noise',
    );
    final client = HttpClient()..connectionTimeout = timeout;
    final expectedFp = endpoint.certFingerprint?.toLowerCase();
    if (expectedFp != null && expectedFp.isNotEmpty) {
      client.badCertificateCallback = (X509Certificate cert, String host, int port) {
        final actual = hexEncode(sha256Bytes(cert.der));
        return actual == expectedFp;
      };
    }
    final ws = await _dial(wsUri, client, timeout);
    try {
      final (noise, incoming) = await _handshake(
        ws,
        endpoint.publicKey,
        deviceId,
        clientKeypair: clientKeypair,
        relayFramed: false,
        timeout: timeout,
      );
      return RemoteTunnel._(ws, noise, false, transportPath: 'lan', incoming: incoming);
    } catch (e) {
      unawaited(ws.close());
      rethrow;
    }
  }

  static Future<RemoteTunnel> _connectRelay(
    RemoteEndpoint endpoint,
    String deviceId,
    X25519Keypair? clientKeypair,
    Duration timeout,
  ) async {
    final relay = endpoint.relayUrl!;
    final wsUri = relay.replace(
      scheme: relay.scheme == 'https' ? 'wss' : 'ws',
      path: '${relay.path}/room/${Uri.encodeComponent(endpoint.roomId!)}',
      queryParameters: const {'role': 'peer'},
    );
    final headers = <String, dynamic>{};
    if (endpoint.relayToken != null && endpoint.relayToken!.isNotEmpty) {
      headers['Authorization'] = 'Bearer ${endpoint.relayToken}';
    }
    final ws = await _dial(wsUri, HttpClient()..connectionTimeout = timeout, timeout, headers: headers);
    try {
      final (noise, incoming) = await _handshake(
        ws,
        endpoint.publicKey,
        deviceId,
        clientKeypair: clientKeypair,
        relayFramed: true,
        timeout: timeout,
      );
      return RemoteTunnel._(ws, noise, true, transportPath: 'relay', incoming: incoming);
    } catch (e) {
      unawaited(ws.close());
      rethrow;
    }
  }

  static Future<(NoiseSession, Stream<dynamic>)> _handshake(
    WebSocket ws,
    String hostPubBase64,
    String deviceId, {
    X25519Keypair? clientKeypair,
    required bool relayFramed,
    required Duration timeout,
  }) async {
    final hostPub = decodeBase64UrlUnpadded(hostPubBase64);
    final clientKP = clientKeypair ?? generateX25519Keypair();
    final init = NoiseIKInitiator(
      localStaticPrivate: clientKP.privateKey,
      localStaticPublic: clientKP.publicKey,
      remoteStaticPublic: hostPub,
    );
    final meta = Uint8List.fromList(utf8.encode(jsonEncode({'deviceId': deviceId, 'client': 'pa-mobile'})));
    final msg1 = init.writeMsg1(meta);

    final msg2Completer = Completer<dynamic>();
    final rest = StreamController<dynamic>();
    ws.listen(
      (event) {
        if (!msg2Completer.isCompleted) {
          msg2Completer.complete(event);
        } else if (!rest.isClosed) {
          rest.add(event);
        }
      },
      onError: (Object err, StackTrace st) {
        if (!msg2Completer.isCompleted) {
          msg2Completer.completeError(err, st);
        } else if (!rest.isClosed) {
          rest.addError(err, st);
        }
      },
      onDone: () {
        if (!msg2Completer.isCompleted) {
          msg2Completer.completeError(const SocketException('closed during noise handshake'));
        }
        if (!rest.isClosed) rest.close();
      },
      cancelOnError: false,
    );

    if (relayFramed) {
      ws.add(jsonEncode({'t': 'blob', 'blob': base64Encode(msg1)}));
    } else {
      ws.add(msg1);
    }

    final first = await msg2Completer.future.timeout(timeout);
    final Uint8List msg2;
    if (relayFramed) {
      final env = jsonDecode(first as String) as Map<String, dynamic>;
      if (env['t'] != 'blob' || env['blob'] is! String) {
        throw const FormatException('unexpected relay handshake reply');
      }
      msg2 = Uint8List.fromList(base64Decode(env['blob'] as String));
    } else {
      msg2 = first is Uint8List ? first : Uint8List.fromList(first as List<int>);
    }

    final (_, session) = init.readMsg2(msg2);
    return (session, rest.stream);
  }

  void _sendEnvelope(Map<String, dynamic> env) {
    if (_closed) throw StateError('RemoteTunnel closed');
    final send = _nativeSend;
    if (send != null) {
      unawaited(send(jsonEncode(env)).catchError((Object _) => _onDone()));
      return;
    }
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(env)));
    final ct = _noise!.encrypt(plain);
    if (_relayFramed) {
      _ws!.add(jsonEncode({'t': 'blob', 'blob': base64Encode(ct)}));
    } else {
      _ws!.add(ct);
    }
  }

  void _onWireMessage(dynamic raw) {
    try {
      if (_nativeSend != null) {
        _dispatch(jsonDecode(raw as String) as Map<String, dynamic>);
        return;
      }
      final Uint8List ct;
      if (_relayFramed) {
        if (raw is! String) return;
        final outer = jsonDecode(raw) as Map<String, dynamic>;
        if (outer['t'] == 'ping') {
          _ws!.add(jsonEncode({'t': 'pong'}));
          return;
        }
        if (outer['t'] != 'blob' || outer['blob'] is! String) return;
        ct = Uint8List.fromList(base64Decode(outer['blob'] as String));
      } else {
        if (raw is! List<int>) return;
        ct = raw is Uint8List ? raw : Uint8List.fromList(raw);
      }

      final plain = _noise!.decrypt(ct);
      _dispatch(jsonDecode(utf8.decode(plain)) as Map<String, dynamic>);
    } catch (_) {
      _onDone();
    }
  }

  void _dispatch(Map<String, dynamic> env) {
      switch (env['t']) {
        case 'http.res':
          final id = env['id'] as String?;
          final c = id == null ? null : _pendingHttp.remove(id);
          if (c != null && !c.isCompleted) {
            final status = (env['status'] as num?)?.toInt() ?? 500;
            final headers = ((env['headers'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v'));
            final bodyB64 = env['bodyB64'] as String? ?? '';
            final body = bodyB64.isEmpty ? Uint8List(0) : Uint8List.fromList(base64Decode(bodyB64));
            c.complete(TunneledHttpResponse(status: status, headers: headers, body: body));
          }
        case 'ws.opened':
          final sid = env['sid'] as String?;
          _wsStreams[sid]?._markOpened();
        case 'ws.text':
          final sid = env['sid'] as String?;
          final data = env['data'] as String?;
          if (data != null) _wsStreams[sid]?._deliverText(data);
        case 'ws.close':
          final sid = env['sid'] as String?;
          final ch = _wsStreams.remove(sid);
          ch?._markClosed((env['code'] as num?)?.toInt(), env['reason'] as String?);
        case 'device.revoked':
          _onDone(code: 4401, reason: 'device-revoked');
          unawaited(close());
        case 'media.opened':
        case 'media.close':
        case 'media.denied':
          if (!_closed) _media.add(env);
      }
  }

  void _onDone({int code = 1006, String reason = 'tunnel-closed'}) {
    if (_closed) return;
    _closed = true;
    for (final c in _pendingHttp.values) {
      if (!c.isCompleted) c.completeError(const SocketException('remote tunnel closed'));
    }
    _pendingHttp.clear();
    _media.close();
    for (final ch in _wsStreams.values) {
      ch._markClosed(code, reason);
    }
    _wsStreams.clear();
    if (!_closedController.isClosed) {
      _closedController.add(null);
      _closedController.close();
    }
  }

  /// Sends one HTTP request through the encrypted Noise IK control tunnel.
  Future<TunneledHttpResponse> request(
    String method,
    String path, {
    Map<String, String> headers = const {},
    Uint8List? body,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final id = uuidV4();
    final c = Completer<TunneledHttpResponse>();
    _pendingHttp[id] = c;
    try {
      _sendEnvelope({
        't': 'http.req',
        'id': id,
        'method': method,
        'path': path,
        if (headers.isNotEmpty) 'headers': headers,
        if (body != null && body.isNotEmpty) 'bodyB64': base64Encode(body),
      });
    } catch (e) {
      _pendingHttp.remove(id);
      rethrow;
    }
    return c.future.timeout(timeout, onTimeout: () {
      _pendingHttp.remove(id);
      throw TimeoutException('tunneled HTTP timeout: $method $path');
    });
  }

  /// Opens a tunneled WebSocket stream (e.g. `/pa-app/ws`) implementing [WsChannel].
  Future<WsChannel> openWebSocket(String path, {Map<String, String> headers = const {}, Duration timeout = const Duration(seconds: 15)}) async {
    final sid = uuidV4();
    final ch = _TunneledWsChannel(this, sid);
    _wsStreams[sid] = ch;
    _sendEnvelope({
      't': 'ws.open',
      'sid': sid,
      'path': path,
      if (headers.isNotEmpty) 'headers': headers,
    });
    await ch._opened.future.timeout(timeout, onTimeout: () {
      _wsStreams.remove(sid);
      throw TimeoutException('tunneled WS open timeout: $path');
    });
    return ch;
  }

  Future<void> close() async {
    _onDone();
    await _sub?.cancel();
    await _ws?.close(1000, 'bye');
  }
}

class _TunneledWsChannel implements WsChannel {
  _TunneledWsChannel(this._tunnel, this._sid);
  final RemoteTunnel _tunnel;
  final String _sid;
  final _opened = Completer<void>();
  final _ctrl = StreamController<String>();
  int? _closeCode;
  String? _closeReason;
  bool _closed = false;

  void _markOpened() {
    if (!_opened.isCompleted) _opened.complete();
  }

  void _deliverText(String text) {
    if (!_closed) _ctrl.add(text);
  }

  void _markClosed(int? code, String? reason) {
    if (_closed) return;
    _closed = true;
    _closeCode = code;
    _closeReason = reason;
    if (!_opened.isCompleted) {
      if (code == 4401) {
        _opened.complete();
      } else {
        _opened.completeError(SocketException('ws closed ($code): $reason'));
      }
    }
    _ctrl.close();
  }

  @override
  Stream<String> get messages => _ctrl.stream;

  @override
  void send(String text) {
    if (_closed || _tunnel.isClosed) return;
    _tunnel._sendEnvelope({'t': 'ws.text', 'sid': _sid, 'data': text});
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) return;
    if (!_tunnel.isClosed) {
      try {
        _tunnel._sendEnvelope({'t': 'ws.close', 'sid': _sid, 'code': code ?? 1000, 'reason': reason ?? ''});
      } catch (_) {}
    }
    _markClosed(code ?? 1000, reason);
  }

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => _closeReason;
}
