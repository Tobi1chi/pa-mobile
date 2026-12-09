import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class OpenRayneo {
  static const defaultPort = 8766;
  static const permissions = [
    'displayText', 'notifications', 'voiceCommands', 'displaySettings', 'camera',
  ];
  static const _key = 'pa.openrayneo';
  final _storage = const FlutterSecureStorage();
  int? port;
  String? _token;
  Map<String, dynamic>? status;
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    final saved = await _storage.read(key: _key);
    if (saved != null) {
      final credentials = jsonDecode(saved) as Map<String, dynamic>;
      port = credentials['port'] as int;
      _token = credentials['token'] as String;
    }
    _loaded = true;
  }

  Future<Map<String, dynamic>> _request(int port, String method, String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 2)
      ..findProxy = (_) => 'DIRECT';
    try {
      return await (() async {
        final uri = Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/v1/pa/$path');
        final request = await client.openUrl(method, uri);
        request.followRedirects = false;
        if (token != null) request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        if (body != null) {
          final bytes = utf8.encode(jsonEncode(body));
          request.headers.contentType = ContentType.json;
          request.contentLength = bytes.length;
          request.add(bytes);
        }
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) throw OpenRayneoException(response.statusCode);
        return jsonDecode(await utf8.decoder.bind(response).join()) as Map<String, dynamic>;
      })().timeout(const Duration(seconds: 3));
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> discover(int port) async {
    try {
      final result = await _request(port, 'GET', 'discover');
      return result['service'] == 'openrayneo' && result['protocol'] == 1;
    } on Exception {
      return false;
    }
  }

  Future<void> pair(int port, String code) async {
    final pairing = await _request(port, 'POST', 'pair', body: {'code': code});
    final token = pairing['token'] as String;
    await _storage.write(key: _key, value: jsonEncode({'port': port, 'token': token}));
    this.port = port;
    _token = token;
    await refresh();
  }

  Future<void> refresh() async {
    await load();
    if (port == null) return;
    try {
      status = await _request(port!, 'GET', 'status', token: _token);
    } on Exception {
      status = null;
    }
  }

  Future<void> update(Map<String, Object?> changes) async {
    if (port == null) return;
    status = await _request(port!, 'PATCH', 'preferences', token: _token, body: changes);
  }

  Future<void> disconnect() async {
    if (port == null) return;
    try {
      await _request(port!, 'DELETE', 'pair', token: _token);
    } on OpenRayneoException catch (error) {
      if (error.status != HttpStatus.unauthorized) rethrow;
    }
    await _storage.delete(key: _key);
    port = null;
    _token = null;
    status = null;
  }

  Future<bool> push(String title, String text, int tier) async {
    await load();
    if (port == null) return false;
    try {
      final result = await _request(port!, 'POST', 'notifications', token: _token,
          body: {'title': title, 'text': text, 'tier': tier});
      return result['queued'] == true;
    } on Exception {
      return false;
    }
  }
}

class OpenRayneoException implements Exception {
  const OpenRayneoException(this.status);
  final int status;
}
