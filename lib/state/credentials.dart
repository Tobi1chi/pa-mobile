import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../protocol/frames.dart';
import '../protocol/pair_uri.dart';
import '../util/uuid.dart';

class Pairing {
  const Pairing({required this.baseUrl, required this.token, required this.device});
  final Uri baseUrl;
  final String token;
  final DeviceInfo device;
}

/// Where the device token lives. The real one is the OS keystore.
abstract class CredentialStore {
  Future<Pairing?> load();
  Future<void> save(Pairing p);
  Future<void> clear();

  /// Stable per-install device id (survives unpairing).
  Future<String> deviceId();
}

class SecureCredentialStore implements CredentialStore {
  SecureCredentialStore([FlutterSecureStorage? storage]) : _s = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _s;

  static const _kBase = 'pa.base';
  static const _kToken = 'pa.token';
  static const _kDevId = 'pa.deviceId';
  static const _kDevName = 'pa.deviceName';
  static const _kPlatform = 'pa.platform';

  @override
  Future<Pairing?> load() async {
    final base = await _s.read(key: _kBase);
    final token = await _s.read(key: _kToken);
    if (base == null || token == null) return null;
    final url = normalizeBaseUrl(base);
    if (url == null) return null;
    return Pairing(
      baseUrl: url,
      token: token,
      device: DeviceInfo(
        id: await deviceId(),
        name: await _s.read(key: _kDevName) ?? '手机',
        platform: await _s.read(key: _kPlatform) ?? 'android',
      ),
    );
  }

  @override
  Future<void> save(Pairing p) async {
    await _s.write(key: _kBase, value: p.baseUrl.toString());
    await _s.write(key: _kToken, value: p.token);
    await _s.write(key: _kDevName, value: p.device.name);
    await _s.write(key: _kPlatform, value: p.device.platform);
  }

  @override
  Future<void> clear() async {
    await _s.delete(key: _kBase);
    await _s.delete(key: _kToken);
  }

  @override
  Future<String> deviceId() async {
    final id = await _s.read(key: _kDevId);
    if (id != null) return id;
    final fresh = uuidV4();
    await _s.write(key: _kDevId, value: fresh);
    return fresh;
  }
}

class MemoryCredentialStore implements CredentialStore {
  Pairing? _p;
  final String _id = uuidV4();
  @override
  Future<void> clear() async => _p = null;
  @override
  Future<String> deviceId() async => _id;
  @override
  Future<Pairing?> load() async => _p;
  @override
  Future<void> save(Pairing p) async => _p = p;
}
