import Foundation

/// One reliable, ordered application stream over independently authenticated paths.
final class HubWire {
  var id = ""
  var epoch = 0
  var path = "offline"
  private(set) var rx: UInt64 = 0
  private(set) var tx: UInt64 = 0
  private var pending: [(UInt64, Data)] = []
  private var partial = Data()
  private var size = 0
  private(set) var counters: [String: Int] = [:]
  var enabled: Bool { !id.isEmpty }
  typealias Sender = (Data) throws -> Void

  func attach(_ type: String = "hub.attach") throws -> Data {
    try JSONSerialization.data(
      withJSONObject: ["t": type, "id": id, "epoch": epoch, "ack": rx] as [String: Any])
  }
  private func confirm(_ ack: UInt64) throws {
    guard ack <= tx else { throw PaFailure.invalid }
    while let first = pending.first, first.0 <= ack {
      size -= first.1.count
      pending.removeFirst()
    }
  }
  func ready(_ msg: PaMap, path: String, sender: Sender) throws {
    guard let next = msg["epoch"] as? Int, next == epoch + 1,
      let value = msg["id"] as? String, !enabled || id == value
    else { throw PaFailure.invalid }
    id = value
    epoch = next
    self.path = path
    partial.removeAll()
    try confirm((msg["ack"] as? NSNumber)?.uint64Value ?? 0)
    try emit(0, Data(), sender)
    for (n, data) in pending { try emit(n, data, sender) }
  }
  private func emit(_ n: UInt64, _ data: Data, _ sender: Sender) throws {
    var offset = 0
    repeat {
      let end = min(offset + 15982, data.count)
      var frame = Data([2, end == data.count ? 1 : 0])
      for value in [n, rx] { withUnsafeBytes(of: value.bigEndian) { frame.append(contentsOf: $0) } }
      frame.append(data[offset..<end])
      try sender(frame)
      offset = end
    } while offset < data.count
  }

  func send(_ env: PaMap, paused: Bool, sender: Sender) throws {
    var envelope = env
    let binary = envelope.removeValue(forKey: "bodyB64") as? String
    var data = try JSONSerialization.data(withJSONObject: envelope)
    if let binary, let body = Data(base64Encoded: binary) {
      data.append(10)
      data.append(body)
    }
    guard data.count <= 8 << 20, size + data.count <= 12 << 20 else { throw PaFailure.invalid }
    tx += 1
    // A stale gesture must never run after a lease or path transition.
    let saved = env["t"] as? String == "media.input" ? Data(#"{"t":"hub.skip"}"#.utf8) : data
    pending.append((tx, saved))
    size += saved.count
    if !paused {
      try emit(tx, data, sender)
      counters[path + ".tx", default: 0] += data.count
    }
  }
  func read(_ frame: Data, sender: Sender) throws -> PaMap? {
    guard frame.first == 2 else { return try PaMap.decode(frame) }
    guard enabled, frame.count >= 18, frame.count <= 16000 else { throw PaFailure.invalid }
    let n = frame[2..<10].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    try confirm(frame[10..<18].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
    if n == 0 { return nil }
    if n <= rx {
      try emit(0, Data(), sender)
      return nil
    }
    guard n == rx + 1, partial.count + frame.count - 18 <= 8 << 20 else { throw PaFailure.invalid }
    partial.append(frame.dropFirst(18))
    if frame[1] == 0 { return nil }
    rx = n
    let data = partial
    partial = Data()
    counters[path + ".rx", default: 0] += data.count
    do { try emit(0, Data(), sender) } catch {
      rx -= 1
      throw error
    }
    if let split = data.firstIndex(of: 10) {
      var envelope = try PaMap.decode(data.prefix(split))
      envelope["bodyB64"] = data.dropFirst(split + 1).base64EncodedString()
      return envelope
    }
    return try PaMap.decode(data)
  }
}
