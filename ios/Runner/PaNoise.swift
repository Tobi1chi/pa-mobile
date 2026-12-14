import CryptoKit
import Foundation

/// The paired host static key is the IK pre-message. Each socket gets a fresh
/// ephemeral key and fresh transport counters, including after relay fallback.
final class PaNoise {
  private typealias Key = Curve25519.KeyAgreement
  private let local: Key.PrivateKey
  private let host: Key.PublicKey
  private let ephemeral = Key.PrivateKey()
  private var transcript = Data("Noise_IK_25519_ChaChaPoly_SHA256".utf8)
  private var chain: Data
  private var writeKey: SymmetricKey?
  private var readKey: SymmetricKey?
  private var sent: UInt64 = 0
  private var received: UInt64 = 0

  init(secret: Data, hostKey: Data) throws {
    local = try Key.PrivateKey(rawRepresentation: secret)
    host = try Key.PublicKey(rawRepresentation: hostKey)
    chain = transcript
    mix(Data("pa-remote-v1".utf8))
    mix(hostKey)
  }

  func initiate(deviceID: String) throws -> Data {
    var packet = ephemeral.publicKey.rawRepresentation
    mix(packet)
    let encrypted = try seal(local.publicKey.rawRepresentation, mixKey(ephemeral, host), 0, transcript)
    mix(encrypted)
    packet.append(encrypted)
    let meta = try JSONSerialization.data(withJSONObject: ["deviceId": deviceID, "client": "pa-mobile"])
    let payload = try seal(meta, mixKey(local, host), 0, transcript)
    mix(payload)
    packet.append(payload)
    return packet
  }

  func finish(_ response: Data) throws {
    guard response.count >= 48, readKey == nil else { throw CryptoKitError.incorrectParameterSize }
    let peer = try Key.PublicKey(rawRepresentation: response.prefix(32))
    mix(peer.rawRepresentation)
    _ = try mixKey(ephemeral, peer)
    _ = try open(response.dropFirst(32), mixKey(local, peer), 0, transcript)
    let keys = derive(Data())
    writeKey = SymmetricKey(data: keys.prefix(32))
    readKey = SymmetricKey(data: keys.suffix(32))
  }

  func encrypt(_ data: Data) throws -> Data {
    guard let key = writeKey, sent < .max else { throw CryptoKitError.incorrectParameterSize }
    let result = try seal(data, key, sent)
    sent += 1
    return result
  }

  func decrypt(_ data: Data) throws -> Data {
    guard let key = readKey, received < .max else { throw CryptoKitError.incorrectParameterSize }
    let result = try open(data, key, received)
    received += 1
    return result
  }

  private func mix(_ bytes: Data) {
    transcript = Data(SHA256.hash(data: transcript + bytes))
  }

  private func derive(_ input: Data) -> Data {
    let keys = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input),
                                      salt: chain, outputByteCount: 64)
    return keys.withUnsafeBytes { Data($0) }
  }

  private func mixKey(_ key: Key.PrivateKey, _ peer: Key.PublicKey) throws -> SymmetricKey {
    let secret = try key.sharedSecretFromKeyAgreement(with: peer)
    let keys = derive(secret.withUnsafeBytes { Data($0) })
    chain = keys.prefix(32)
    return SymmetricKey(data: keys.suffix(32))
  }

  private func nonce(_ count: UInt64) throws -> ChaChaPoly.Nonce {
    let raw = Data(count: 4) + withUnsafeBytes(of: count.littleEndian) { Data($0) }
    return try ChaChaPoly.Nonce(data: raw)
  }

  private func seal(_ bytes: Data, _ key: SymmetricKey, _ n: UInt64, _ ad: Data = Data()) throws -> Data {
    let box = try ChaChaPoly.seal(bytes, using: key, nonce: nonce(n), authenticating: ad)
    return box.ciphertext + box.tag
  }

  private func open(_ bytes: Data, _ key: SymmetricKey, _ n: UInt64, _ ad: Data = Data()) throws -> Data {
    guard bytes.count >= 16 else { throw CryptoKitError.incorrectParameterSize }
    let box = try ChaChaPoly.SealedBox(nonce: nonce(n), ciphertext: bytes.dropLast(16), tag: bytes.suffix(16))
    return try ChaChaPoly.open(box, using: key, authenticating: ad)
  }
}
