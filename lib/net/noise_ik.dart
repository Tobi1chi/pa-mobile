// Pure-Dart, zero-dependency implementation of Noise_IK_25519_ChaChaPoly_SHA256
// compatible with pa-remote's Go sidecar (github.com/flynn/noise).
//
// Primitives:
// - SHA-256 (FIPS 180-4) + HMAC-SHA256 + HKDF-SHA256
// - X25519 (RFC 7748)
// - ChaCha20-Poly1305 AEAD (RFC 8439)
// - Noise IK handshake with prologue "pa-remote-v1"

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

final Uint8List noisePrologue = Uint8List.fromList(utf8.encode('pa-remote-v1'));
final Uint8List _protocolName = Uint8List.fromList(utf8.encode('Noise_IK_25519_ChaChaPoly_SHA256'));

// ---- Base64url helpers -----------------------------------------------------

Uint8List decodeBase64UrlUnpadded(String s) {
  final mod = s.length % 4;
  final padded = mod == 0 ? s : '$s${'=' * (4 - mod)}';
  return Uint8List.fromList(base64Url.decode(padded));
}

String encodeBase64UrlUnpadded(Uint8List bytes) => base64Url.encode(bytes).replaceAll('=', '');

String hexEncode(Uint8List bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

// ---- SHA-256 (FIPS 180-4) --------------------------------------------------

const _shaK = <int>[
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

int _rotr32(int x, int n) => ((x & 0xffffffff) >>> n) | ((x << (32 - n)) & 0xffffffff);

Uint8List sha256Bytes(List<int> data) {
  var h0 = 0x6a09e667;
  var h1 = 0xbb67ae85;
  var h2 = 0x3c6ef372;
  var h3 = 0xa54ff53a;
  var h4 = 0x510e527f;
  var h5 = 0x9b05688c;
  var h6 = 0x1f83d9ab;
  var h7 = 0x5be0cd19;

  final len = data.length;
  final bitLen = len * 8;
  final padLen = ((len + 9 + 63) ~/ 64) * 64;
  final msg = Uint8List(padLen);
  msg.setAll(0, data);
  msg[len] = 0x80;
  final view = ByteData.sublistView(msg);
  view.setUint32(padLen - 8, (bitLen ~/ 0x100000000) & 0xffffffff, Endian.big);
  view.setUint32(padLen - 4, bitLen & 0xffffffff, Endian.big);

  final w = Uint32List(64);
  for (var offset = 0; offset < padLen; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = view.getUint32(offset + i * 4, Endian.big);
    }
    for (var i = 16; i < 64; i++) {
      final s0 = _rotr32(w[i - 15], 7) ^ _rotr32(w[i - 15], 18) ^ (w[i - 15] >>> 3);
      final s1 = _rotr32(w[i - 2], 17) ^ _rotr32(w[i - 2], 19) ^ (w[i - 2] >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xffffffff;
    }

    var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
    for (var i = 0; i < 64; i++) {
      final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
      final ch = (e & f) ^ ((~e & 0xffffffff) & g);
      final temp1 = (h + s1 + ch + _shaK[i] + w[i]) & 0xffffffff;
      final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final temp2 = (s0 + maj) & 0xffffffff;

      h = g;
      g = f;
      f = e;
      e = (d + temp1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (temp1 + temp2) & 0xffffffff;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
    h5 = (h5 + f) & 0xffffffff;
    h6 = (h6 + g) & 0xffffffff;
    h7 = (h7 + h) & 0xffffffff;
  }

  final out = Uint8List(32);
  final ov = ByteData.sublistView(out);
  ov.setUint32(0, h0, Endian.big);
  ov.setUint32(4, h1, Endian.big);
  ov.setUint32(8, h2, Endian.big);
  ov.setUint32(12, h3, Endian.big);
  ov.setUint32(16, h4, Endian.big);
  ov.setUint32(20, h5, Endian.big);
  ov.setUint32(24, h6, Endian.big);
  ov.setUint32(28, h7, Endian.big);
  return out;
}

Uint8List _hmacSha256(Uint8List key, Uint8List data) {
  final k = Uint8List(64);
  if (key.length > 64) {
    k.setAll(0, sha256Bytes(key));
  } else {
    k.setAll(0, key);
  }
  final ipad = Uint8List(64 + data.length);
  final opad = Uint8List(64 + 32);
  for (var i = 0; i < 64; i++) {
    ipad[i] = k[i] ^ 0x36;
    opad[i] = k[i] ^ 0x5c;
  }
  ipad.setAll(64, data);
  opad.setAll(64, sha256Bytes(ipad));
  return sha256Bytes(opad);
}

(Uint8List, Uint8List) _hkdf2(Uint8List chainingKey, Uint8List inputKeyMaterial) {
  final tempKey = _hmacSha256(chainingKey, inputKeyMaterial);
  final out1 = _hmacSha256(tempKey, Uint8List.fromList(const [1]));
  final b2 = Uint8List(out1.length + 1)
    ..setAll(0, out1)
    ..[out1.length] = 2;
  final out2 = _hmacSha256(tempKey, b2);
  return (out1, out2);
}

// ---- X25519 (RFC 7748) -----------------------------------------------------

final BigInt _p25519 = (BigInt.one << 255) - BigInt.from(19);
final BigInt _a24 = BigInt.from(121665);
final Uint8List _basepoint = Uint8List(32)..[0] = 9;

BigInt _modP(BigInt x) {
  final r = x % _p25519;
  return r.isNegative ? r + _p25519 : r;
}

BigInt _decodeLittleEndian(Uint8List b) {
  var r = BigInt.zero;
  for (var i = b.length - 1; i >= 0; i--) {
    r = (r << 8) | BigInt.from(b[i]);
  }
  return r;
}

Uint8List _encodeLittleEndian32(BigInt v) {
  final out = Uint8List(32);
  var cur = v;
  for (var i = 0; i < 32; i++) {
    out[i] = (cur & BigInt.from(0xff)).toInt();
    cur = cur >> 8;
  }
  return out;
}

Uint8List x25519(Uint8List scalar, Uint8List uCoord) {
  final kBytes = Uint8List.fromList(scalar);
  kBytes[0] &= 248;
  kBytes[31] &= 127;
  kBytes[31] |= 64;
  final k = _decodeLittleEndian(kBytes);

  final uBytes = Uint8List.fromList(uCoord);
  uBytes[31] &= 127;
  final x1 = _decodeLittleEndian(uBytes) % _p25519;

  var x2 = BigInt.one;
  var z2 = BigInt.zero;
  var x3 = x1;
  var z3 = BigInt.one;
  var swap = 0;

  for (var t = 254; t >= 0; t--) {
    final kt = ((k >> t) & BigInt.one).toInt();
    swap ^= kt;
    if (swap != 0) {
      final tx = x2; x2 = x3; x3 = tx;
      final tz = z2; z2 = z3; z3 = tz;
    }
    swap = kt;

    final a = _modP(x2 + z2);
    final aa = _modP(a * a);
    final b = _modP(x2 - z2);
    final bb = _modP(b * b);
    final e = _modP(aa - bb);
    final c = _modP(x3 + z3);
    final d = _modP(x3 - z3);
    final da = _modP(d * a);
    final cb = _modP(c * b);
    x3 = _modP((da + cb) * (da + cb));
    z3 = _modP(x1 * _modP((da - cb) * (da - cb)));
    x2 = _modP(aa * bb);
    z2 = _modP(e * _modP(aa + _modP(_a24 * e)));
  }

  if (swap != 0) {
    final tx = x2; x2 = x3; x3 = tx;
    final tz = z2; z2 = z3; z3 = tz;
  }

  final invZ2 = z2.modPow(_p25519 - BigInt.two, _p25519);
  return _encodeLittleEndian32(_modP(x2 * invZ2));
}

typedef X25519Keypair = ({Uint8List privateKey, Uint8List publicKey});

X25519Keypair generateX25519Keypair([Random? rng]) {
  final r = rng ?? Random.secure();
  final priv = Uint8List.fromList(List<int>.generate(32, (_) => r.nextInt(256)));
  final pub = x25519(priv, _basepoint);
  return (privateKey: priv, publicKey: pub);
}

// ---- ChaCha20-Poly1305 AEAD (RFC 8439) -------------------------------------

int _rotl32(int v, int c) => ((v << c) & 0xffffffff) | ((v & 0xffffffff) >>> (32 - c));

void _quarterRound(Uint32List x, int a, int b, int c, int d) {
  x[a] = (x[a] + x[b]) & 0xffffffff; x[d] = _rotl32(x[d] ^ x[a], 16);
  x[c] = (x[c] + x[d]) & 0xffffffff; x[b] = _rotl32(x[b] ^ x[c], 12);
  x[a] = (x[a] + x[b]) & 0xffffffff; x[d] = _rotl32(x[d] ^ x[a], 8);
  x[c] = (x[c] + x[d]) & 0xffffffff; x[b] = _rotl32(x[b] ^ x[c], 7);
}

Uint8List _chacha20Block(Uint8List key, int counter, Uint8List nonce12) {
  final kv = ByteData.sublistView(key);
  final nv = ByteData.sublistView(nonce12);
  final state = Uint32List(16)
    ..[0] = 0x61707865
    ..[1] = 0x3320646e
    ..[2] = 0x79622d32
    ..[3] = 0x6b206574
    ..[4] = kv.getUint32(0, Endian.little)
    ..[5] = kv.getUint32(4, Endian.little)
    ..[6] = kv.getUint32(8, Endian.little)
    ..[7] = kv.getUint32(12, Endian.little)
    ..[8] = kv.getUint32(16, Endian.little)
    ..[9] = kv.getUint32(20, Endian.little)
    ..[10] = kv.getUint32(24, Endian.little)
    ..[11] = kv.getUint32(28, Endian.little)
    ..[12] = counter & 0xffffffff
    ..[13] = nv.getUint32(0, Endian.little)
    ..[14] = nv.getUint32(4, Endian.little)
    ..[15] = nv.getUint32(8, Endian.little);

  final work = Uint32List.fromList(state);
  for (var i = 0; i < 10; i++) {
    _quarterRound(work, 0, 4, 8, 12);
    _quarterRound(work, 1, 5, 9, 13);
    _quarterRound(work, 2, 6, 10, 14);
    _quarterRound(work, 3, 7, 11, 15);
    _quarterRound(work, 0, 5, 10, 15);
    _quarterRound(work, 1, 6, 11, 12);
    _quarterRound(work, 2, 7, 8, 13);
    _quarterRound(work, 3, 4, 9, 14);
  }

  final out = Uint8List(64);
  final ov = ByteData.sublistView(out);
  for (var i = 0; i < 16; i++) {
    ov.setUint32(i * 4, (work[i] + state[i]) & 0xffffffff, Endian.little);
  }
  return out;
}

Uint8List _chacha20Xor(Uint8List key, int counter, Uint8List nonce12, Uint8List input) {
  final out = Uint8List(input.length);
  var ctr = counter;
  for (var off = 0; off < input.length; off += 64) {
    final block = _chacha20Block(key, ctr++, nonce12);
    final take = min(64, input.length - off);
    for (var i = 0; i < take; i++) {
      out[off + i] = input[off + i] ^ block[i];
    }
  }
  return out;
}

final BigInt _polyP = (BigInt.one << 130) - BigInt.from(5);

Uint8List _poly1305Mac(Uint8List otk32, Uint8List msg) {
  final rBytes = Uint8List.fromList(otk32.sublist(0, 16));
  rBytes[3] &= 15;
  rBytes[7] &= 15;
  rBytes[11] &= 15;
  rBytes[15] &= 15;
  rBytes[4] &= 252;
  rBytes[8] &= 252;
  rBytes[12] &= 252;

  final r = _decodeLittleEndian(rBytes);
  final s = _decodeLittleEndian(otk32.sublist(16, 32));
  var acc = BigInt.zero;

  for (var off = 0; off < msg.length; off += 16) {
    final end = min(off + 16, msg.length);
    final chunk = Uint8List(end - off + 1);
    chunk.setAll(0, msg.sublist(off, end));
    chunk[end - off] = 1;
    acc = ((acc + _decodeLittleEndian(chunk)) * r) % _polyP;
  }

  final tag = acc + s;
  final out = Uint8List(16);
  var cur = tag;
  for (var i = 0; i < 16; i++) {
    out[i] = (cur & BigInt.from(0xff)).toInt();
    cur = cur >> 8;
  }
  return out;
}

Uint8List _poly1305AeadInput(Uint8List ad, Uint8List ct) {
  final adPad = (16 - (ad.length % 16)) % 16;
  final ctPad = (16 - (ct.length % 16)) % 16;
  final buf = Uint8List(ad.length + adPad + ct.length + ctPad + 16);
  var off = 0;
  buf.setAll(off, ad);
  off += ad.length + adPad;
  buf.setAll(off, ct);
  off += ct.length + ctPad;
  final v = ByteData.sublistView(buf);
  v.setUint32(off, ad.length & 0xffffffff, Endian.little);
  v.setUint32(off + 4, (ad.length ~/ 0x100000000) & 0xffffffff, Endian.little);
  v.setUint32(off + 8, ct.length & 0xffffffff, Endian.little);
  v.setUint32(off + 12, (ct.length ~/ 0x100000000) & 0xffffffff, Endian.little);
  return buf;
}

Uint8List _noiseNonce(int n) {
  final nonce = Uint8List(12);
  final v = ByteData.sublistView(nonce);
  // Noise ChaChaPoly nonce: 4 zero bytes + 8-byte little-endian uint64 counter.
  v.setUint32(4, n & 0xffffffff, Endian.little);
  v.setUint32(8, (n ~/ 0x100000000) & 0xffffffff, Endian.little);
  return nonce;
}

Uint8List _aeadEncrypt(Uint8List key, int nonce, Uint8List ad, Uint8List plaintext) {
  final n12 = _noiseNonce(nonce);
  final otk = _chacha20Block(key, 0, n12).sublist(0, 32);
  final ct = _chacha20Xor(key, 1, n12, plaintext);
  final tag = _poly1305Mac(otk, _poly1305AeadInput(ad, ct));
  return Uint8List(ct.length + 16)
    ..setAll(0, ct)
    ..setAll(ct.length, tag);
}

Uint8List _aeadDecrypt(Uint8List key, int nonce, Uint8List ad, Uint8List ciphertextWithTag) {
  if (ciphertextWithTag.length < 16) throw const FormatException('noise ciphertext too short');
  final n12 = _noiseNonce(nonce);
  final otk = _chacha20Block(key, 0, n12).sublist(0, 32);
  final ct = ciphertextWithTag.sublist(0, ciphertextWithTag.length - 16);
  final tag = ciphertextWithTag.sublist(ciphertextWithTag.length - 16);
  final expected = _poly1305Mac(otk, _poly1305AeadInput(ad, ct));
  var diff = 0;
  for (var i = 0; i < 16; i++) {
    diff |= tag[i] ^ expected[i];
  }
  if (diff != 0) throw const FormatException('noise AEAD authentication failed');
  return _chacha20Xor(key, 1, n12, ct);
}

// ---- Noise IK State Machine ------------------------------------------------

class NoiseCipherState {
  NoiseCipherState(this._key);
  final Uint8List? _key;
  int _nonce = 0;

  bool get hasKey => _key != null;

  Uint8List encryptWithAd(Uint8List ad, Uint8List plaintext) {
    final k = _key;
    if (k == null) return Uint8List.fromList(plaintext);
    final out = _aeadEncrypt(k, _nonce++, ad, plaintext);
    return out;
  }

  Uint8List decryptWithAd(Uint8List ad, Uint8List ciphertext) {
    final k = _key;
    if (k == null) return Uint8List.fromList(ciphertext);
    final out = _aeadDecrypt(k, _nonce++, ad, ciphertext);
    return out;
  }

  Uint8List encrypt(Uint8List plaintext) => encryptWithAd(Uint8List(0), plaintext);
  Uint8List decrypt(Uint8List ciphertext) => decryptWithAd(Uint8List(0), ciphertext);
}

class NoiseSession {
  NoiseSession({required this.send, required this.recv, required this.remoteStaticPublicKey});
  final NoiseCipherState send;
  final NoiseCipherState recv;
  final Uint8List remoteStaticPublicKey;

  Uint8List encrypt(Uint8List plaintext) => send.encrypt(plaintext);
  Uint8List decrypt(Uint8List ciphertext) => recv.decrypt(ciphertext);
}

class NoiseIKInitiator {
  NoiseIKInitiator({
    required this.localStaticPrivate,
    required this.localStaticPublic,
    required this.remoteStaticPublic,
    Uint8List? prologue,
  }) : _prologue = prologue ?? noisePrologue {
    // InitializeSymmetric("Noise_IK_25519_ChaChaPoly_SHA256") -> exactly 32 bytes!
    _h = _protocolName.length <= 32
        ? (Uint8List(32)..setAll(0, _protocolName))
        : sha256Bytes(_protocolName);
    _ck = Uint8List.fromList(_h);
    _cs = NoiseCipherState(null);
    _mixHash(_prologue);
    // IK pre-message: <- s (responder static public key known in advance)
    _mixHash(remoteStaticPublic);
  }

  final Uint8List localStaticPrivate;
  final Uint8List localStaticPublic;
  final Uint8List remoteStaticPublic;
  final Uint8List _prologue;

  late Uint8List _h;
  late Uint8List _ck;
  late NoiseCipherState _cs;
  Uint8List? _ephemeralPriv;

  void _mixHash(Uint8List data) {
    final combined = Uint8List(_h.length + data.length)
      ..setAll(0, _h)
      ..setAll(_h.length, data);
    _h = sha256Bytes(combined);
  }

  void _mixKey(Uint8List ikm) {
    final (ck, tempK) = _hkdf2(_ck, ikm);
    _ck = ck;
    _cs = NoiseCipherState(tempK);
  }

  Uint8List _encryptAndHash(Uint8List plaintext) {
    final ct = _cs.encryptWithAd(_h, plaintext);
    _mixHash(ct);
    return ct;
  }

  Uint8List _decryptAndHash(Uint8List ciphertext) {
    final pt = _cs.decryptWithAd(_h, ciphertext);
    _mixHash(ciphertext);
    return pt;
  }

  /// Writes Noise IK message 1: -> e, es, s, ss + encrypted payload.
  Uint8List writeMsg1(Uint8List payload, [Random? rng]) {
    final eph = generateX25519Keypair(rng);
    _ephemeralPriv = eph.privateKey;
    final out = BytesBuilder();

    // e
    out.add(eph.publicKey);
    _mixHash(eph.publicKey);

    // es = DH(e, rs)
    _mixKey(x25519(eph.privateKey, remoteStaticPublic));

    // s (encrypted static public key)
    out.add(_encryptAndHash(localStaticPublic));

    // ss = DH(s, rs)
    _mixKey(x25519(localStaticPrivate, remoteStaticPublic));

    // payload
    out.add(_encryptAndHash(payload));
    return out.toBytes();
  }

  /// Reads Noise IK message 2: <- e, ee, se + payload, returning (payload, NoiseSession).
  (Uint8List, NoiseSession) readMsg2(Uint8List msg2) {
    if (msg2.length < 32 + 16) throw const FormatException('noise msg2 too short');
    final ephPriv = _ephemeralPriv;
    if (ephPriv == null) throw StateError('writeMsg1 must be called before readMsg2');

    // e (responder ephemeral public key)
    final re = msg2.sublist(0, 32);
    _mixHash(re);

    // ee = DH(e, re)
    _mixKey(x25519(ephPriv, re));

    // se = DH(s, re)
    _mixKey(x25519(localStaticPrivate, re));

    // payload
    final payload = _decryptAndHash(msg2.sublist(32));

    // Split() -> (c1: initiator->responder, c2: responder->initiator)
    final (kSend, kRecv) = _hkdf2(_ck, Uint8List(0));
    return (
      payload,
      NoiseSession(
        send: NoiseCipherState(kSend),
        recv: NoiseCipherState(kRecv),
        remoteStaticPublicKey: Uint8List.fromList(remoteStaticPublic),
      ),
    );
  }
}
