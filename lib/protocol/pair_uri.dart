import 'dart:convert';

/// Remote edge parameters carried by `pa-remote://pair?...` (no Tailscale required).
class RemoteEndpoint {
  const RemoteEndpoint({
    required this.publicKey,
    this.certFingerprint,
    this.roomId,
    this.lanUrl,
    this.relayUrl,
    this.relayToken,
  });

  /// Base64url (unpadded) 32-byte host static X25519 public key for Noise IK.
  final String publicKey;

  /// Lowercase hex SHA-256 of the host's pinned self-signed LAN TLS certificate.
  final String? certFingerprint;

  /// Anonymous relay room identifier `SHA-256(PK_host || salt)`.
  final String? roomId;

  /// L0 LAN edge URL (e.g. `https://192.168.1.10:8790`).
  final Uri? lanUrl;

  /// L2 Zero-knowledge relay URL (e.g. `https://relay.example.com`).
  final Uri? relayUrl;

  /// Lightweight anti-abuse bearer token for relay (isolated from E2EE keys).
  final String? relayToken;

  /// Primary display/fallback base URI.
  Uri get preferredBaseUrl => lanUrl ?? relayUrl ?? Uri.parse('https://pa-remote.local');

  Map<String, dynamic> toJson() => {
        'pk': publicKey,
        if (certFingerprint != null) 'fp': certFingerprint,
        if (roomId != null) 'room': roomId,
        if (lanUrl != null) 'lan': lanUrl.toString(),
        if (relayUrl != null) 'relay': relayUrl.toString(),
        if (relayToken != null) 'rtok': relayToken,
      };

  static RemoteEndpoint? fromJson(Map<String, dynamic> j) {
    final pk = j['pk'] as String?;
    if (pk == null || pk.isEmpty) return null;
    final lanRaw = j['lan'] as String?;
    final relayRaw = j['relay'] as String?;
    return RemoteEndpoint(
      publicKey: pk,
      certFingerprint: (j['fp'] as String?)?.trim().toLowerCase(),
      roomId: (j['room'] as String?)?.trim(),
      lanUrl: lanRaw == null ? null : normalizeBaseUrl(lanRaw),
      relayUrl: relayRaw == null ? null : normalizeBaseUrl(relayRaw),
      relayToken: (j['rtok'] as String?)?.trim(),
    );
  }

  String encode() => jsonEncode(toJson());
  static RemoteEndpoint? decode(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? fromJson(decoded) : null;
    } catch (_) {
      return null;
    }
  }
}

/// Parses pairing QR payloads:
/// - New:    `pa-remote://pair?v=1&code=<code>&pk=<pubkey>&fp=<certFp>&room=<roomId>&lan=<url>&relay=<url>`
/// - Legacy: `pa-app://pair?host=<base>&code=<code>`
class PairTarget {
  const PairTarget({required this.baseUrl, required this.code, this.remote});
  final Uri baseUrl;
  final String code;
  final RemoteEndpoint? remote;

  bool get isRemote => remote != null;

  static PairTarget? parse(String raw) {
    final Uri u;
    try {
      u = Uri.parse(raw.trim());
    } on FormatException {
      return null;
    }
    if (u.host != 'pair') return null;

    if (u.scheme == 'pa-remote') {
      final code = u.queryParameters['code']?.trim();
      final pk = u.queryParameters['pk']?.trim();
      if (code == null || code.isEmpty || pk == null || pk.isEmpty) return null;
      final lanRaw = u.queryParameters['lan'];
      final relayRaw = u.queryParameters['relay'];
      final lan = lanRaw == null ? null : normalizeBaseUrl(lanRaw);
      final relay = relayRaw == null ? null : normalizeBaseUrl(relayRaw);
      if (lan == null && relay == null) return null;
      final fp = u.queryParameters['fp']?.trim().toLowerCase();
      final room = u.queryParameters['room']?.trim();
      final rtok = u.queryParameters['rtok']?.trim();
      final remote = RemoteEndpoint(
        publicKey: pk,
        certFingerprint: fp == null || fp.isEmpty ? null : fp,
        roomId: room == null || room.isEmpty ? null : room,
        lanUrl: lan,
        relayUrl: relay,
        relayToken: rtok == null || rtok.isEmpty ? null : rtok,
      );
      return PairTarget(baseUrl: remote.preferredBaseUrl, code: code, remote: remote);
    }

    if (u.scheme == 'pa-app') {
      final host = u.queryParameters['host'];
      final code = u.queryParameters['code'];
      if (host == null || code == null || code.trim().isEmpty) return null;
      final base = normalizeBaseUrl(host);
      if (base == null) return null;
      return PairTarget(baseUrl: base, code: code.trim());
    }

    return null;
  }
}

/// Accepts `https://host[:port][/prefix]` (http allowed for local development)
/// and returns it without a trailing slash, or null if unusable.
Uri? normalizeBaseUrl(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (!s.contains('://')) s = 'https://$s';
  final Uri u;
  try {
    u = Uri.parse(s);
  } on FormatException {
    return null;
  }
  if (u.scheme != 'https' && u.scheme != 'http') return null;
  if (u.host.isEmpty) return null;
  var path = u.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return u.replace(path: path, query: null, fragment: null);
}

/// `ws(s)://…/pa-app/ws` for a base URL.
Uri wsUrlFor(Uri base) =>
    base.replace(scheme: base.scheme == 'https' ? 'wss' : 'ws', path: '${base.path}/pa-app/ws');

/// Resolves a path relative to the base (keeps any path prefix on the base).
Uri httpUrlFor(Uri base, String path) => base.replace(path: '${base.path}$path');

/// `avatarUrl` from the host may be absolute or relative to the base
/// (e.g. `/pa-app/avatar?v=3`).
Uri resolveAvatarUrl(Uri base, String avatarUrl) {
  final fallback = httpUrlFor(base, '/pa-app/avatar');
  if (avatarUrl.trim().isEmpty) return fallback;
  final u = Uri.tryParse(avatarUrl.trim());
  if (u == null) return fallback;
  if (u.hasScheme) return u;
  var path = u.path.startsWith('/') ? u.path : '/${u.path}';
  // A relative path that already carries the base prefix is used as is.
  if (base.path.isEmpty || !path.startsWith('${base.path}/')) path = '${base.path}$path';
  return base.replace(path: path, query: u.hasQuery ? u.query : null);
}
