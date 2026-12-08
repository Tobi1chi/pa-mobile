/// Parses the pairing QR payload `pa-app://pair?host=<base>&code=<code>`.
class PairTarget {
  const PairTarget({required this.baseUrl, required this.code});
  final Uri baseUrl;
  final String code;

  static PairTarget? parse(String raw) {
    final Uri u;
    try {
      u = Uri.parse(raw.trim());
    } on FormatException {
      return null;
    }
    if (u.scheme != 'pa-app' || u.host != 'pair') return null;
    final host = u.queryParameters['host'];
    final code = u.queryParameters['code'];
    if (host == null || code == null || code.trim().isEmpty) return null;
    final base = normalizeBaseUrl(host);
    if (base == null) return null;
    return PairTarget(baseUrl: base, code: code.trim());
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
