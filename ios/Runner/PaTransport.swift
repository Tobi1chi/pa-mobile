import CryptoKit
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

    func request(relayed: Bool) throws -> URLRequest {
      guard let base = relayed ? relay : lan, var parts = URLComponents(string: base),
            parts.host != nil, parts.scheme == "https" || (!relayed && parts.scheme == "http") else {
        throw PaFailure.invalid
      }
      parts.scheme = parts.scheme == "https" ? "wss" : "ws"
      parts.path += relayed ? "/room/" + (room ?? "") : "/pa-remote/noise"
      if relayed { parts.queryItems = [URLQueryItem(name: "role", value: "peer")] }
      guard let url = parts.url else { throw PaFailure.invalid }
      var request = URLRequest(url: url)
      if relayed, let rtok, !rtok.isEmpty { request.setValue("Bearer " + rtok, forHTTPHeaderField: "Authorization") }
      return request
    }
  }

  let scope, token, privateKey, publicKey: String
  var dbPath: String
  let device: Device
  let remote: Remote

  func noise() throws -> PaNoise {
    func key(_ raw: String) throws -> Data {
      let padded = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
      guard let data = Data(base64Encoded: padded + String(repeating: "=", count: (4 - padded.count % 4) % 4)),
            data.count == 32 else { throw PaFailure.invalid }
      return data
    }
    return try PaNoise(secret: key(privateKey), hostKey: key(remote.pk))
  }

  private static var query: PaMap {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "dev.paopen.pa_mobile.runtime",
     kSecAttrAccount as String: "paired-v1"]
  }

  func save() throws {
    let value: PaMap = [kSecValueData as String: try JSONEncoder().encode(self),
                        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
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

private final class PaTrust: NSObject, URLSessionTaskDelegate {
  let fingerprint: String?
  init(_ fingerprint: String?) { self.fingerprint = fingerprint }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    guard let fingerprint, !fingerprint.isEmpty,
          challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    guard let trust = challenge.protectionSpace.serverTrust,
          let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
          SHA256.hash(data: SecCertificateCopyData(cert) as Data)
            .map({ String(format: "%02x", $0) }).joined() == fingerprint.lowercased() else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
}

/// All state, Noise counters and SQLite writes are confined to queue. Task
/// identity invalidates every late callback, including in-flight relay frames.
final class PaTransport {
  let binding: PaBinding
  let inbox: PaInbox
  let files: HubFiles
  private var hub = HubWire()
  private var peer: HubPeer?
  private var onIroh = false
  private var resuming = false
  private var handshaking = false
  private var media: PaMap = [:]
  var mediaPath: ((Bool) -> Void)?
  var mediaPacket: ((UInt8,Data) -> Void)?
  private var watching: String?
  func capture(_ bytes:Data) { if onIroh { peer?.capture(bytes) } }
  private var hubEnabled: Bool { UserDefaults.standard.object(forKey:"pa.hub") as? Bool ?? true }
  func status(_ diagnose: Bool) throws -> PaMap {
    if diagnose && hub.enabled && online && !resuming { try write(["t":"hub.status"]) }
    return ["hub":hub.enabled && online && !resuming,"enabled":hubEnabled,"path":online && !resuming ? hub.path : "offline",
      "epoch":hub.epoch,"media":media,"rx":Int(hub.rx),"tx":Int(hub.tx),"bytes":hub.counters,
      "reason":onIroh ? (hub.path == "iroh-direct" ? "Iroh 直连就绪" : "Iroh 中继就绪") : hub.epoch > 1 ? "已恢复连接" : "初始连接"]
  }
  func setHub(_ value: Bool) {
    UserDefaults.standard.set(value,forKey:"pa.hub")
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
  private var session: URLSession?
  private var socket: URLSessionWebSocketTask?
  private var noise: PaNoise?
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
      guard let self, self.online && self.hub.enabled else { throw PaFailure.offline }
      try self.write(envelope)
    }
    files.publish = { [weak self] raw, local in
      guard let self else { throw PaFailure.offline }
      try self.enqueue(raw,local:local)
      self.event?(["kind":"filesChanged"])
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
    if socket == nil && !onIroh {
      connect(relay: binding.remote.lan == nil)
    } else if online && !resuming {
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
    state = ["phase": phase, "kind": "state", "path": onIroh ? hub.path : relay ? "relay" : "lan", "attempt": retryCount]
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
    guard network else { update("waiting", ["lastError": "offline"]); return }
    self.relay = relay
    handshaking=true
    if !resuming {update("connecting")}
    do {
      let request = try binding.remote.request(relayed: relay)
      let handshake = try binding.noise()
      let initial = try handshake.initiate(deviceID: binding.device.id)
      let trust = PaTrust(relay ? nil : binding.remote.fp)
      let session = URLSession(configuration: .ephemeral, delegate: trust, delegateQueue: nil)
      let socket = session.webSocketTask(with: request)
      socket.maximumMessageSize = 32 * 1024 * 1024
      self.session = session
      self.socket = socket
      self.noise = handshake
      if !resuming { sid = UUID().uuidString }
      schedule(relay ? 10 : 4) { $0.fail() }
      socket.resume()
      try wire(initial)
      receive(socket)
    } catch { fail() }
  }

  private func close() {
    timer?.cancel()
    let connected = socket != nil || onIroh || resuming
    if hub.enabled && online && !resuming { try? hub.send(["t":"hub.end"],paused:false,sender:push) }
    files.disconnect()
    peer?.close()
    peer = nil
    onIroh = false
    resuming = false
    hub = HubWire()
    mediaPath?(false)
    watching = nil
    media = [:]
    socket?.cancel(with: .goingAway, reason: nil)
    socket = nil
    session?.invalidateAndCancel()
    session = nil
    noise = nil
    welcome = nil
    pingID = nil
    if connected { onDisconnect?() }
  }

  private func fail(code: Int? = nil) {
    if code == nil, resuming, !relay, network, binding.remote.relayAvailable {
      socket?.cancel(with: .goingAway, reason: nil)
      session?.invalidateAndCancel()
      connect(relay:true)
      return
    }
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
    if !network { update("waiting", ["lastError": "offline"]); return }
    if fallback { connect(relay: true); return }
    let delay = min(30, 1 << min(5, retryCount))
    retryCount += 1
    update("waiting", ["retryAt": Int(Date().addingTimeInterval(Double(delay)).timeIntervalSince1970 * 1000)])
    schedule(Double(delay)) { $0.retry() }
  }

  private func write(_ envelope: PaMap) throws {
    if hub.enabled {
      let before = hub.tx
      do {try hub.send(envelope,paused:resuming,sender:push)}
      catch {
        guard onIroh, hub.tx>before, let peer else {throw error}
        peer.failure?()
      }
    }
    else { try push(JSONSerialization.data(withJSONObject: envelope)) }
  }

  private func push(_ clear: Data) throws {
    if onIroh {
      guard let peer else {throw PaFailure.offline}
      try peer.send(clear)
      return
    }
    guard let noise, socket != nil else { throw PaFailure.offline }
    try wire(noise.encrypt(clear))
  }

  private func probeIroh() {
    guard online, hub.enabled, !onIroh, peer == nil, let p = try? HubPeer(binding,queue:queue) else {return}
    peer = p
    p.signal = { [weak self] env in try self?.write(env) }
    p.ready = { [weak self,weak p] in
      guard let self, let p, self.peer === p else {return}
      try p.send(self.hub.attach())
    }
    p.media = mediaPacket
    p.incoming = { [weak self] bytes in try self?.packet(bytes,iroh:true) }
    p.failure = { [weak self,weak p] in
      guard let self, let p, self.peer === p else {return}
      self.peer = nil
      p.close()
      if self.onIroh {
        self.onIroh = false
        self.mediaPath?(false)
        self.resuming = true
        self.files.disconnect()
        self.connect(relay:self.relay)
      } else {
        try? self.push(self.hub.attach("hub.recover"))
        self.queue.asyncAfter(deadline:.now()+15) { [weak self] in self?.probeIroh() }
      }
    }
    p.routeChanged = { [weak self,weak p] in
      guard let self, let p, self.peer === p, self.onIroh else {return}
      self.hub.path = p.path
      self.update("online")
    }
    do {try p.start()} catch {p.failure?()}
    queue.asyncAfter(deadline:.now()+25) { [weak self,weak p] in
      if self?.onIroh == false {p?.failure?()}
    }
  }

  private func sendText(_ raw: String) throws {
    try write(["t": "ws.text", "sid": sid, "data": raw])
  }

  private func wire(_ data: Data) throws {
    if relay {
      sendWire(.string(try ["t": "blob", "blob": data.base64EncodedString()].encoded()))
    } else {
      sendWire(.data(data))
    }
  }

  private func sendWire(_ message: URLSessionWebSocketTask.Message) {
    guard let socket else { return }
    socket.send(message) { [weak self] error in
      if error != nil {
        self?.queue.async { [weak self] in
          if let self, self.socket === socket { self.fail() }
        }
      }
    }
  }

  private func receive(_ socket: URLSessionWebSocketTask) {
    socket.receive { [weak self] result in
      self?.queue.async { [weak self] in
        guard let self, self.socket === socket else { return }
        do {
          try self.incoming(result.get())
          if self.socket === socket { self.receive(socket) }
        } catch { self.fail() }
      }
    }
  }

  private func incoming(_ message: URLSessionWebSocketTask.Message) throws {
    guard let noise else { throw PaFailure.offline }
    let packet: Data
    switch message {
    case .data(let data) where !relay: packet = data
    case .string(let text) where relay:
      let wrapper = try PaMap.decode(Data(text.utf8))
      if wrapper["t"] as? String == "ping" { sendWire(.string(#"{"t":"pong"}"#)); return }
      guard wrapper["t"] as? String == "blob",
            let data = Data(base64Encoded: try wrapper.required("blob")) else { throw PaFailure.invalid }
      packet = data
    default: throw PaFailure.invalid
    }
    if handshaking {
      handshaking=false
      try noise.finish(packet)
      if !resuming {update("authenticating")}
      schedule(15) { $0.fail() }
      if resuming {try push(hub.attach())}
      else {try write(["t": "ws.open", "sid": sid, "path": "/pa-app/ws"])}
      return
    }
    try self.packet(noise.decrypt(packet), iroh:false)
  }

  private func packet(_ clear:Data,iroh:Bool) throws {
    guard let envelope = try hub.read(clear,sender:push) else {return}
    let kind = try envelope.required("t")
    if kind == "hub.ready" {
      onIroh = iroh
      resuming = false
      try hub.ready(envelope,path:iroh ? (peer?.path ?? "offline") : relay ? "relay" : "lan",sender:push)
      mediaPath?(iroh)
      if iroh {
        if watching != nil {try peer?.subscribe()}
        let old = socket
        socket = nil
        old?.cancel(with:.goingAway, reason:nil)
        session?.invalidateAndCancel()
        session = nil
        noise = nil
      }
      lastRX = Date()
      update("online")
      heartbeat()
      files.online()
      probeIroh()
      return
    }
    if kind == "hub.reset" {fail();return}
    if kind == "hub.skip" {return}
    if kind == "hub.status" {media=envelope["headers"] as? PaMap ?? [:];return}
    let id = (envelope["sessionId"] ?? envelope["id"]) as? String ?? ""
    if kind == "media.probe" {try write(["t":"media.pong","id":id]); return}
    if kind == "media.opened", envelope["kind"] as? String == "browser" {
      watching = id
      if onIroh {try peer?.subscribe()}
    }
    if kind == "media.close", id == watching {watching = nil}
    if id.hasPrefix("hub-") && kind.hasPrefix("hub.iroh.") {
      if let peer, peer.id == id {try peer.receive(envelope)}
      return
    }
    if kind == "http.res" && id.hasPrefix("file-") { files.receive(envelope);return }
    if kind == "device.revoked" { fail(code: 4401); return }
    guard envelope["sid"] as? String == sid else {
      event?(["kind": "envelope", "data": try envelope.encoded()])
      return
    }
    switch kind {
    case "ws.opened":
      let info = Bundle.main.infoDictionary ?? [:]
      let client: [String: Any] = ["runtime": "swift",
        "version": info["CFBundleShortVersionString"] as? String ?? "",
        "build": Int(info["CFBundleVersion"] as? String ?? "") ?? 0]
      try sendText(["t": "hello", "v": 1, "device": binding.device.json, "client": client,
                    "token": binding.token, "lastSeq": try inbox.cursor()].encoded())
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
      if hubEnabled {try write(["t":"hub.open"])}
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
