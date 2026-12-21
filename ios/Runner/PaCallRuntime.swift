import AVFoundation
import Flutter
import WebRTC

/// The peer and microphone belong to the process, including a CallKit answer
/// before a Flutter view is attached. Signaling shares the paired Noise tunnel.
final class PaCallRuntime {
  static let shared = PaCallRuntime()
  var send: (([String: Any]) -> Void)?
  var onEnd: (() -> Void)?
  var active: Bool { peer != nil }
  private var peer: PaVoicePeer?
  private var channel: FlutterMethodChannel?
  let factory: RTCPeerConnectionFactory = {
    RTCInitializeSSL()
    return RTCPeerConnectionFactory()
  }()

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "dev.paopen.pa_mobile/call", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] method, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      let args = method.arguments as? [String: Any]
      let id = args?["id"] as? String
      switch method.method {
      case "snapshot": return result(self.peer?.snapshot())
      case "level":
        guard let peer = self.peer, peer.id == id else { return result(0.0) }
        return peer.level(result)
      case "start":
        guard self.peer == nil, let id, let ticket = args?["ticket"] as? String,
              AVAudioSession.sharedInstance().recordPermission == .granted else {
          return result(FlutterError(code: "unavailable", message: "无法启动通话", details: nil))
        }
        self.start(ticket: ticket, sessionId: id)
      case "hangup":
        if self.peer?.id == id { self.hangup() }
      case "control":
        if self.peer?.id == id, let text = args?["data"] as? String { self.peer?.control(text) }
      default: return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
  }

  func start(ticket: String, sessionId: String = "voice-" + UUID().uuidString) {
    guard peer == nil else { return }
    guard AVAudioSession.sharedInstance().recordPermission == .granted, send != nil else {
      onEnd?()
      return
    }
    let call = PaVoicePeer(id: sessionId, ticket: ticket, factory: factory)
    peer = call
    call.state = { [weak self] snapshot in self?.channel?.invokeMethod("state", arguments: snapshot) }
    call.signal = { [weak self] envelope in self?.send?(envelope) }
    call.finished = { [weak self] in
      self?.peer = nil
      self?.onEnd?()
    }
    call.begin()
  }

  func receive(_ envelope: [String: Any]) -> Bool {
    guard let peer, (envelope["sessionId"] as? String ?? envelope["id"] as? String) == peer.id else { return false }
    switch envelope["t"] as? String {
    case "rtc.ice_servers": peer.offer(envelope["iceServers"] as? [[String: Any]] ?? [])
    case "rtc.answer":
      if let sdp = envelope["sdp"] as? String { peer.answer(sdp) }
    case "rtc.ice":
      if let candidate = envelope["candidate"] as? String {
        peer.ice(RTCIceCandidate(sdp: candidate, sdpMLineIndex: (envelope["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0,
                                 sdpMid: envelope["sdpMid"] as? String))
      }
    case "rtc.close": peer.end()
    default: return false
    }
    return true
  }
  func disconnect(sessionID: String? = nil) {
    if let sessionID, sessionID != peer?.id { return }
    peer?.end("主机连接已断开", signalClose: false)
  }
  func hangup() {
    peer?.control(#"{"type":"hangup"}"#)
    peer?.end(local: true)
  }
}

private final class PaVoicePeer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
  let id: String
  let ticket: String
  let factory: RTCPeerConnectionFactory
  var state: (([String: Any]) -> Void)?
  var signal: (([String: Any]) -> Void)?
  var finished: (() -> Void)?
  private var pc: RTCPeerConnection?
  private var channel: RTCDataChannel?
  private var mic: RTCAudioTrack?
  private var connectedAt: Int64?
  private var phase = "connecting"
  private var voiceState = "idle"
  private var disconnected = false
  private var reconnectTimer: Timer?
  private var errorNotice: String?
  private var speaker = true
  private var muted = false
  private var controls: [(String, String)] = []
  private var timer: Timer?
  private var pending: [RTCIceCandidate] = []
  private var answered = false
  private let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

  init(id: String, ticket: String, factory: RTCPeerConnectionFactory) {
    self.id = id
    self.ticket = ticket
    self.factory = factory
  }

  func snapshot(_ notice: String? = nil) -> [String: Any] {
    var view: [String: Any] = ["id": id, "phase": phase, "muted": muted, "speakerphone": speaker,
                               "controls": controls.map { $0.1 }]
    view["startedAt"] = connectedAt
    view["notice"] = notice
    return view
  }

  func begin() {
    state?(snapshot())
    deadline(25)
    signal?(["t": "rtc.ice_servers", "id": id])
  }

  func level(_ result: @escaping FlutterResult) {
    guard let pc else { return result(0.0) }
    pc.statistics { report in
      let peak = report.statistics.values.compactMap { ($0.values["audioLevel"] as? NSNumber)?.doubleValue }.max()
      DispatchQueue.main.async { result(peak ?? 0.0) }
    }
  }

  private func deadline(_ seconds: TimeInterval) {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
      self?.end("语音连接超时")
    }
  }

  func offer(_ servers: [[String: Any]]) {
    guard pc == nil else { return }
    let config = RTCConfiguration()
    config.sdpSemantics = .unifiedPlan
    config.iceServers = servers.compactMap { item in
      let value = item["urls"] ?? item["URLs"]
      let urls = value as? [String] ?? (value as? String).map { [$0] } ?? []
      guard !urls.isEmpty else { return nil }
      return RTCIceServer(urlStrings: urls, username: (item["username"] ?? item["Username"]) as? String,
                          credential: (item["credential"] ?? item["Credential"]) as? String)
    }
    if config.iceServers.isEmpty { config.iceServers = [RTCIceServer(urlStrings: ["stun:stun.cloudflare.com:3478"])] }
    let audio = AVAudioSession.sharedInstance()
    do {
      try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
      try audio.setActive(true)
    } catch { return end("无法获取通话音频") }
    guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
      return end("无法创建语音连接")
    }
    self.pc = pc
    let track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "mic")
    mic = track
    track.isEnabled = !muted
    pc.add(track, streamIds: ["voice"])
    channel = pc.dataChannel(forLabel: "pa-voice-ctrl", configuration: RTCDataChannelConfiguration())
    channel?.delegate = self
    pc.offer(for: constraints) { [weak self] sdp, error in
      DispatchQueue.main.async {
        guard let self, let pc = self.pc else { return }
        guard let sdp, error == nil else { return self.end("语音协商失败") }
        pc.setLocalDescription(sdp) { [weak self] error in
          DispatchQueue.main.async {
            guard let self, self.pc != nil else { return }
            if error != nil { return self.end("语音协商失败") }
            self.signal?(["t": "rtc.offer", "sessionId": self.id, "kind": "voice", "sdp": sdp.sdp, "voiceTicket": self.ticket])
          }
        }
      }
    }
  }

  func answer(_ sdp: String) {
    pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
      DispatchQueue.main.async {
        guard let self, self.pc != nil else { return }
        if error != nil { return self.end("语音协商失败") }
        self.answered = true
        for candidate in self.pending { self.ice(candidate) }
        self.pending.removeAll()
      }
    }
  }
  func ice(_ candidate: RTCIceCandidate) {
    if answered { pc?.add(candidate) { _ in } } else { pending.append(candidate) }
  }
  func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pc === peerConnection else { return }
      self.signal?(["t": "rtc.ice", "sessionId": self.id, "candidate": candidate.sdp,
                    "sdpMid": candidate.sdpMid ?? "", "sdpMLineIndex": candidate.sdpMLineIndex])
    }
  }
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pc === peerConnection else { return }
      switch newState {
      case .disconnected:
        self.disconnected = true
        self.reconnectTimer?.invalidate()
        self.reconnectTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
          self?.end("通话重连超时")
        }
        self.updatePhase()
      case .connected, .completed:
        self.disconnected = false
        self.reconnectTimer?.invalidate()
        self.updatePhase()
      case .failed, .closed: self.end("通话连接已断开")
      default: break
      }
    }
  }
  private func updatePhase() {
    if disconnected || voiceState == "reconnecting" {
      phase = "reconnecting"
    } else if voiceState == "live" {
      timer?.invalidate()
      phase = "live"
      if connectedAt == nil { connectedAt = Int64(Date().timeIntervalSince1970 * 1000) }
    } else {
      phase = "connecting"
    }
    state?(snapshot())
  }

  func control(_ text: String) {
    let payload = Data(text.utf8)
    guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return }
    switch obj["type"] as? String {
    case "mute":
      muted = obj["muted"] as? Bool == true
      mic?.isEnabled = !muted
      state?(snapshot())
    case "speaker":
      let enabled = obj["enabled"] as? Bool == true
      do {
        try AVAudioSession.sharedInstance().overrideOutputAudioPort(enabled ? .speaker : .none)
        speaker = enabled
        state?(snapshot())
      } catch { state?(snapshot("音频输出切换失败")) }
      return
    default: break
    }
    if channel?.readyState == .open { channel?.sendData(RTCDataBuffer(data: payload, isBinary: false)) }
  }
  func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
    guard !buffer.isBinary, let text = String(data: buffer.data, encoding: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any],
          let type = obj["type"] as? String else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.channel === dataChannel else { return }
      var key = type
      switch type {
      case "welcome", "hello.ok": key = "welcome"
      case "caption", "transcript": key = "caption:" + (obj["role"] as? String ?? "")
      case "task": key = "task:" + ((obj["task"] as? [String: Any])?["id"] as? String ?? "")
      case "state":
        if let connection = obj["connection"] as? String {
          if connection == "ended" { return self.end() }
          if connection == "live", self.voiceState != connection {
            self.errorNotice = nil
            self.controls.removeAll { $0.0 == "notice" }
          }
          self.voiceState = connection
        }
      case "notice":
        let level = obj["level"] as? String
        if level == "error" || (level == "warn" && self.connectedAt == nil && self.errorNotice == nil) {
          self.errorNotice = obj["text"] as? String
        }
      default: return
      }
      self.controls.removeAll { $0.0 == key }
      self.controls.append((key, text))
      if key == "state" { self.updatePhase() } else { self.state?(self.snapshot()) }
    }
  }
  func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
    guard dataChannel.readyState == .closed else { return }
    DispatchQueue.main.async { [weak self] in
      if self?.channel === dataChannel { self?.end("语音通道已断开") }
    }
  }
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
  func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}

  func end(_ notice: String? = nil, signalClose: Bool = true, local: Bool = false) {
    guard phase != "ended" else { return }
    let message = errorNotice ?? notice ?? (connectedAt == nil ? "语音尚未接通，连接已关闭" : nil)
    timer?.invalidate()
    reconnectTimer?.invalidate()
    mic?.isEnabled = false
    channel?.delegate = nil
    channel?.close()
    channel = nil
    pc?.delegate = nil
    pc?.close()
    pc = nil
    mic = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    phase = "ended"
    controls.removeAll()
    state?(snapshot(local ? nil : message))
    if signalClose { signal?(["t": "rtc.close", "sessionId": id]) }
    finished?()
  }
}
