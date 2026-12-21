import Foundation
import Network
import Security

struct PaBinding: Codable {
  struct Device: Codable {
    let id, name, platform: String
    var json: PaMap { ["id": id, "name": name, "platform": platform] }
  }

  struct Remote: Codable {
    let pk: String
    let fp, lan, relay, room, rtok: String?
    var relayAvailable: Bool { relay != nil && room?.isEmpty == false }

  }

  let scope, token, privateKey, publicKey: String
  var dbPath: String
  let device: Device
  let remote: Remote

  private static var query: PaMap {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "dev.paopen.pa_mobile.runtime",
      kSecAttrAccount as String: "paired-v1",
    ]
  }

  func save() throws {
    let value: PaMap = [
      kSecValueData as String: try JSONEncoder().encode(self),
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    var status = SecItemUpdate(Self.query as CFDictionary, value as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(Self.query.merging(value) { _, b in b } as CFDictionary, nil)
    }
    if status != errSecSuccess { throw PaFailure.keychain }
  }

  static func load() throws -> PaBinding? {
    var query = Self.query
    query[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = item as? Data else { throw PaFailure.keychain }
    var saved = try JSONDecoder().decode(Self.self, from: bytes)
    // iOS may relocate the application container on update. sqflite_darwin
    // opens pa_thread.db under NSDocumentDirectory in the current container.
    if let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      saved.dbPath = root.appendingPathComponent("pa_thread.db").path
    }
    return saved
  }

  static func forget() throws {
    let status = SecItemDelete(query as CFDictionary)
    if status != errSecSuccess && status != errSecItemNotFound { throw PaFailure.keychain }
  }
}

/// Stores, notifications and OS lifecycle live on the platform queue.
/// Hub framing, path recovery, media and block IO live in the Rust core.
final class PaTransport {
  let binding: PaBinding
  let inbox: PaInbox
  let files: HubFiles
  private var peer: HubPeer?
  private var report: PaMap = [:]
  private var route: String { report["path"] as? String ?? (relay ? "relay" : "lan") }
  private var connectedHub: Bool { report["hub"] as? Bool == true && route != "offline" }
  var mediaPath: ((Bool) -> Void)?
  var mediaPacket: ((UInt8, Data) -> Void)?
  func capture(_ bytes: Data) { if route.hasPrefix("iroh-") { peer?.capture(bytes) } }
  private var hubEnabled: Bool { UserDefaults.standard.object(forKey: "pa.hub") as? Bool ?? true }
  func status(_ diagnose: Bool) throws -> PaMap {
    if diagnose && connectedHub && online { try write(["t": "hub.status"]) }
    var state = report
    state["hub"] = connectedHub && online
    state["enabled"] = hubEnabled
    state["path"] = online ? route : "offline"
    return state
  }
  func setHub(_ value: Bool) {
    UserDefaults.standard.set(value, forKey: "pa.hub")
    close()
    if enabled { retry() }
  }
  var event: ((PaMap) -> Void)?
  var notify: ((PaMap) -> Void)?
  var synced: ((Bool) -> Void)?
  var onDisconnect: (() -> Void)?
  var voiceSessionID: String?
  var foreground = false
  var online: Bool { phase == "online" }

  private let queue: DispatchQueue
  private let monitor = NWPathMonitor()
  private var sid = ""
  private var relay = false
  private var phase = "waiting"
  private var state: PaMap = ["phase": "waiting"]
  private var welcome: String?
  private var retryCount = 0
  private var enabled = false
  private var network = true
  private var timer: DispatchWorkItem?
  private var lastRX = Date()
  private var pingID: String?
  private var pingAt = Date()
  private var needsCompletion = false
  private var receivedNew = false

  init(_ binding: PaBinding, queue: DispatchQueue) throws {
    self.binding = binding
    self.queue = queue
    inbox = try PaInbox(path: binding.dbPath, scope: binding.scope)
    if try inbox.meta("native.revoked") == binding.scope { throw PaFailure.stale }
    files = try HubFiles(binding, queue: queue)
    files.send = { [weak self] envelope in
      guard let self, self.online && self.connectedHub, let peer = self.peer else {
        throw PaFailure.offline
      }
      try peer.send(envelope, file: true)
    }
    files.publish = { [weak self] raw, local in
      guard let self else { throw PaFailure.offline }
      try self.enqueue(raw, local: local)
      self.event?(["kind": "filesChanged"])
    }
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self else { return }
      let available = path.status != .unsatisfied
      guard available != self.network else { return }
      self.network = available
      if self.enabled && self.phase != "stopped" {
        if available { self.retry() } else { self.fail() }
      }
    }
    monitor.start(queue: queue)
  }

  deinit { monitor.cancel() }

  func replay() {
    event?(state)
    if let welcome { event?(["kind": "frame", "data": welcome]) }
  }

  func resume(backgroundSync: Bool = false) {
    if backgroundSync {
      needsCompletion = true
      receivedNew = false
    }
    enabled = true
    files.importShares()
    if phase != "stopped" { retry() }
  }

  func retry() {
    guard enabled else { return }
    if peer == nil {
      connect(relay: binding.remote.lan == nil)
    } else if online && route != "offline" {
      ping()
    }
  }

  func pause() {
    enabled = false
    needsCompletion = false
    close()
    if phase != "stopped" { update("waiting") }
  }

  func enqueue(_ raw: String, local: [String: String]) throws {
    try inbox.enqueue(raw, local: local)
    if online {
      do { try sendText(raw) } catch { fail() }
    }
  }

  func send(_ envelope: PaMap) throws {
    guard online else { throw PaFailure.offline }
    guard envelope["sid"] as? String != sid, envelope["path"] as? String != "/pa-app/ws" else {
      throw PaFailure.invalid
    }
    try write(envelope)
  }

  private func update(_ phase: String, _ extra: PaMap = [:]) {
    self.phase = phase
    state = ["phase": phase, "kind": "state", "path": route, "attempt": retryCount]
    state.merge(extra) { _, value in value }
    event?(state)
  }

  private func schedule(_ seconds: TimeInterval, _ work: @escaping (PaTransport) -> Void) {
    timer?.cancel()
    let task = DispatchWorkItem { [weak self] in
      if let self, self.enabled { work(self) }
    }
    timer = task
    queue.asyncAfter(deadline: .now() + seconds, execute: task)
  }

  private func connect(relay: Bool) {
    guard network else {
      update("waiting", ["lastError": "offline"])
      return
    }
    self.relay = relay
    sid = UUID().uuidString
    update("connecting")
    let core = HubPeer(queue: queue)
    peer = core
    core.event = { [weak self] tag, data in try self?.packet(tag, data) }
    core.failure = { [weak self] in self?.fail() }
    schedule(relay ? 16 : 7) { $0.fail() }
    do { try core.start(binding, relay: relay) } catch { fail() }
  }

  private func close() {
    timer?.cancel()
    let connected = peer != nil
    files.disconnect()
    peer?.close()
    peer = nil
    report = [:]
    mediaPath?(false)
    welcome = nil
    pingID = nil
    if connected { onDisconnect?() }
  }

  private func fail(code: Int? = nil) {
    let fallback = phase != "online" && !relay && binding.remote.relayAvailable
    close()
    if let code, let reason = [4401: "unauthorized", 4409: "replaced", 4426: "version"][code] {
      if code == 4401 {
        enabled = false
        files.forget()
        try? inbox.revoke()
        try? PaBinding.forget()
      }
      update("stopped", ["stopReason": reason])
      return
    }
    guard enabled else { return }
    if !network {
      update("waiting", ["lastError": "offline"])
      return
    }
    if fallback {
      connect(relay: true)
      return
    }
    let delay = min(30, 1 << min(5, retryCount))
    retryCount += 1
    update(
      "waiting",
      ["retryAt": Int(Date().addingTimeInterval(Double(delay)).timeIntervalSince1970 * 1000)])
    schedule(Double(delay)) { $0.retry() }
  }

  private func write(_ envelope: PaMap) throws {
    guard let peer else { throw PaFailure.offline }
    try peer.send(envelope)
  }
  private func sendText(_ raw: String) throws {
    try write(["t": "ws.text", "sid": sid, "data": raw])
  }

  private func packet(_ tag: UInt8, _ data: Data) throws {
    switch tag {
    case 3:
      update("authenticating")
      schedule(15) { $0.fail() }
      try write(["t": "ws.open", "sid": sid, "path": "/pa-app/ws"])
      return
    case 2, 9:
      report = try PaMap.decode(data)
      if tag == 2 {
        mediaPath?(route.hasPrefix("iroh-"))
        lastRX = Date()
        update("online")
        heartbeat()
        files.online()
      }
      return
    case 4:
      report["path"] = "offline"
      mediaPath?(false)
      files.disconnect()
      update("online")
      return
    case 6, 8:
      mediaPacket?(tag, data)
      return
    case 0: break
    default: throw PaFailure.invalid
    }
    let envelope = try PaMap.decode(data)
    let kind = try envelope.required("t")
    let id = envelope["id"] as? String ?? ""
    if kind == "http.res" && id.hasPrefix("file-") {
      files.receive(envelope)
      return
    }
    if kind == "device.revoked" {
      fail(code: 4401)
      return
    }
    guard envelope["sid"] as? String == sid else {
      event?(["kind": "envelope", "data": try envelope.encoded()])
      return
    }
    switch kind {
    case "ws.opened":
      let info = Bundle.main.infoDictionary ?? [:]
      let client: [String: Any] = [
        "runtime": "swift",
        "version": info["CFBundleShortVersionString"] as? String ?? "",
        "build": Int(info["CFBundleVersion"] as? String ?? "") ?? 0,
      ]
      try sendText(
        [
          "t": "hello", "v": 1, "device": binding.device.json, "client": client,
          "token": binding.token, "lastSeq": try inbox.cursor(),
        ].encoded())
    case "ws.close": fail(code: envelope["code"] as? Int)
    case "ws.text": try frame(envelope.required("data"))
    default: break
    }
  }

  private func frame(_ raw: String) throws {
    let frame = try PaMap.decode(Data(raw.utf8))
    let kind = try frame.required("t")
    lastRX = Date()
    var info: PaMap = ["kind": "frame", "data": raw]
    switch kind {
    case "welcome":
      guard frame["v"] as? Int == 1, let hostSeq = frame["seq"] as? Int else {
        fail(code: 4426)
        return
      }
      let pending = try inbox.resume(hostSeq: hostSeq)
      welcome = raw
      retryCount = 0
      update("online")
      if hubEnabled { try write(["t": "hub.open"]) }
      for record in pending { try sendText(record) }
      ping()
    case "ping": try sendText(["t": "pong", "ts": frame["ts"] ?? 0].encoded())
    case "pong":
      if let pingID, frame["ts"] as? String == pingID {
        self.pingID = nil
        update("online", ["rttMs": max(0, Int(Date().timeIntervalSince(pingAt) * 1000))])
        if needsCompletion {
          needsCompletion = false
          synced?(receivedNew)
          receivedNew = false
        }
      }
    case "accepted":
      try inbox.accepted(frame.required("clientId"))
    case "deliver", "approval", "approval-state":
      let saved = try inbox.store(frame, raw: raw)
      try sendText(["t": "ack", "seq": saved.seq].encoded())
      info["isNew"] = saved.isNew
      if saved.isNew { receivedNew = true }
      if saved.isNew && !foreground || kind == "approval-state" { notify?(frame) }
    default: break
    }
    if online { heartbeat() }
    if kind != "ping" && kind != "pong" { event?(info) }
  }

  private func ping() {
    guard online else { return }
    let id = UUID().uuidString
    pingAt = Date()
    pingID = id
    do {
      try sendText(["t": "ping", "ts": id].encoded())
      heartbeat()
    } catch { fail() }
  }

  private func heartbeat() {
    let dead = lastRX.addingTimeInterval(60)
    let due = max(lastRX, pingAt).addingTimeInterval(25)
    schedule(max(0, min(due, dead).timeIntervalSinceNow)) { transport in
      if Date() >= dead { transport.fail() } else { transport.ping() }
    }
  }
}
