// HTTP side of protocol v1: pairing, file upload/download, avatar.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../protocol/frames.dart';
import '../protocol/pair_uri.dart';
import 'noise_ik.dart';
import 'remote_transport.dart';

enum PairError { notFound, expired, tooMany, badRequest, network, server }

class PairException implements Exception {
  PairException(this.kind, [this.detail]);
  final PairError kind;
  final String? detail;
  @override
  String toString() => 'PairException($kind)';
}

class PairResult {
  const PairResult({required this.token, required this.agent});
  final String token;
  final AgentInfo agent;
}

class HostApiException implements Exception {
  const HostApiException(this.status, [this.detail]);

  /// HTTP status, or 0 for network failures.
  final int status;
  final String? detail;
  bool get unauthorized => status == 401;
  @override
  String toString() => 'HostApiException($status)';
}

class HostApi {
  HostApi({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  static const _timeout = Duration(seconds: 20);

  Future<PairResult> pairRemote(
    RemoteEndpoint endpoint,
    String code,
    DeviceInfo device, {
    X25519Keypair? clientKeypair,
  }) async {
    final RemoteTunnel tunnel;
    try {
      tunnel = await RemoteTunnel.connect(
        endpoint: endpoint,
        deviceId: device.id,
        clientKeypair: clientKeypair,
      );
    } catch (e) {
      throw PairException(PairError.network, e.runtimeType.toString());
    }
    try {
      final res = await tunnel.request(
        'POST',
        '/pa-app/pair',
        headers: const {'Content-Type': 'application/json'},
        body: Uint8List.fromList(utf8.encode(jsonEncode({'code': code, 'device': device.toJson()}))),
        timeout: _timeout,
      );
      return _decodePairResponse(res.status, res.bodyText);
    } on PairException {
      rethrow;
    } catch (e) {
      throw PairException(PairError.network, e.runtimeType.toString());
    } finally {
      await tunnel.close();
    }
  }

  PairResult _decodePairResponse(int statusCode, String body) {
    switch (statusCode) {
      case 200:
        try {
          final j = jsonDecode(body) as Map<String, dynamic>;
          return PairResult(
            token: j['token'] as String,
            agent: AgentInfo.fromJson((j['agent'] as Map).cast<String, dynamic>()),
          );
        } catch (_) {
          throw PairException(PairError.server, 'bad body');
        }
      case 404:
        throw PairException(PairError.notFound);
      case 410:
        throw PairException(PairError.expired);
      case 429:
        throw PairException(PairError.tooMany);
      case 400:
        throw PairException(PairError.badRequest);
      default:
        throw PairException(PairError.server, '$statusCode');
    }
  }

  Future<PairResult> pair(Uri base, String code, DeviceInfo device) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            httpUrlFor(base, '/pa-app/pair'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': code, 'device': device.toJson()}),
          )
          .timeout(_timeout);
    } catch (e) {
      throw PairException(PairError.network, e.runtimeType.toString());
    }
    return _decodePairResponse(res.statusCode, res.body);
  }

  Future<String> uploadFileViaTunnel(RemoteTunnel tunnel, String token, Uint8List bytes, {required String mime, String? name}) async {
    final res = await tunnel.request(
      'POST',
      '/pa-app/files',
      headers: {
        ...authHeaders(token),
        'Content-Type': mime,
        if (name != null) 'X-File-Name': Uri.encodeComponent(name),
      },
      body: bytes,
      timeout: const Duration(seconds: 120),
    );
    if (res.status != 200) throw HostApiException(res.status);
    try {
      return (jsonDecode(res.bodyText) as Map)['id'] as String;
    } catch (_) {
      throw HostApiException(res.status, 'bad body');
    }
  }

  Future<Uint8List> downloadViaTunnel(RemoteTunnel tunnel, String pathWithQuery, String token) async {
    final buffer = BytesBuilder(copy: false);
    final ranged = pathWithQuery.startsWith('/pa-app/files/');
    int? total;
    do {
      final at = buffer.length;
      final res = await tunnel.request('GET', pathWithQuery, headers: {
        ...authHeaders(token),
        if (ranged) 'Range': 'bytes=$at-${at + 262143}',
      }, timeout: const Duration(seconds: 60));
      if (res.status == 200 && at == 0) return res.body;
      if (res.status != 206) throw HostApiException(res.status);
      final range = res.headers['content-range'] ?? '';
      total ??= int.tryParse(range.split('/').last);
      if (total == null || res.body.isEmpty ||
          range != 'bytes $at-${at + res.body.length - 1}/$total') {
        throw const HostApiException(416);
      }
      buffer.add(res.body);
    } while (buffer.length < total);
    return buffer.takeBytes();
  }

  Map<String, String> authHeaders(String token) => {'Authorization': 'Bearer $token'};

  Future<String> uploadFile(Uri base, String token, Uint8List bytes, {required String mime, String? name}) async {
    final http.Response res;
    try {
      res = await _client
          .post(
            httpUrlFor(base, '/pa-app/files'),
            headers: {
              ...authHeaders(token),
              'Content-Type': mime,
              // Header values must be ASCII; percent-encode the name.
              if (name != null) 'X-File-Name': Uri.encodeComponent(name),
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 120));
    } catch (e) {
      throw HostApiException(0, e.runtimeType.toString());
    }
    if (res.statusCode != 200) throw HostApiException(res.statusCode);
    try {
      return (jsonDecode(res.body) as Map)['id'] as String;
    } catch (_) {
      throw HostApiException(res.statusCode, 'bad body');
    }
  }

  Uri fileUrl(Uri base, String id) => httpUrlFor(base, '/pa-app/files/${Uri.encodeComponent(id)}');

  Future<Uri?> respondToCall(Uri base, String token, String key, {required bool answer}) async {
    final res = await _client.post(httpUrlFor(base, '/pa-app/call'),
        headers: {...authHeaders(token), 'content-type': 'application/json'},
        body: jsonEncode({'key': key, 'answer': answer})).timeout(_timeout);
    if (res.statusCode != 200) throw HostApiException(res.statusCode);
    if (!answer) return null;
    return _callUrl(res.body);
  }

  Future<Uri?> respondToCallViaTunnel(RemoteTunnel tunnel, String token, String key, {required bool answer}) async {
    final res = await tunnel.request(
      'POST',
      '/pa-app/call',
      headers: {...authHeaders(token), 'content-type': 'application/json'},
      body: Uint8List.fromList(utf8.encode(jsonEncode({'key': key, 'answer': answer}))),
      timeout: _timeout,
    );
    if (res.status != 200) throw HostApiException(res.status);
    return answer ? _callUrl(res.bodyText) : null;
  }

  Uri _callUrl(String raw) {
    final body = jsonDecode(raw) as Map<String, dynamic>;
    final uri = Uri.tryParse(body['url'] as String? ?? '');
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) throw HostApiException(200, 'invalid call URL');
    return uri;
  }

  Future<Uri> startCallViaTunnel(RemoteTunnel tunnel, String token) async {
    final res = await tunnel.request(
      'POST', '/pa-app/call',
      headers: {...authHeaders(token), 'content-type': 'application/json'},
      body: Uint8List.fromList(utf8.encode('{"start":true}')),
      timeout: _timeout,
    );
    if (res.status != 200) throw HostApiException(res.status);
    return _callUrl(res.bodyText);
  }

  Future<Uint8List> download(Uri url, String token, {bool sendAuth = true}) async {
    final http.Response res;
    try {
      res = await _client.get(url, headers: sendAuth ? authHeaders(token) : const {}).timeout(const Duration(seconds: 60));
    } catch (e) {
      throw HostApiException(0, e.runtimeType.toString());
    }
    if (res.statusCode != 200) throw HostApiException(res.statusCode);
    return res.bodyBytes;
  }

  void close() => _client.close();
}

/// Only send the bearer token to the paired host itself.
bool sameOrigin(Uri a, Uri b) => a.scheme == b.scheme && a.host == b.host && a.port == b.port;
