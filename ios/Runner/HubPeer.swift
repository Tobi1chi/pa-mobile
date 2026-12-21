import Foundation
import WebRTC

/// Data only. Keeps voice devices and browser leases independent of the socket.
final class HubPeer: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
  let id = "hub-" + UUID().uuidString
  private let queue: DispatchQueue
  private let noise: PaNoise
  private let device: String
  private var pc: RTCPeerConnection?
  private var dc: RTCDataChannel?
  private var established = false
  private var answered = false
  private var pending: [RTCIceCandidate] = []
  private var closed = false
  var signal: ((PaMap) throws -> Void)?
  var failure: (() -> Void)?
  var incoming: ((Data) throws -> Void)?
  var ready: (() throws -> Void)?
  init(_ pair: PaBinding, queue: DispatchQueue) throws {
    device = pair.device.id
    noise = try pair.noise()
    self.queue = queue
    super.init()
  }
  private func post(_ f: @escaping (HubPeer) throws -> Void) {
    queue.async { [weak self] in
      guard let self, !self.closed else { return }
      do { try f(self) } catch { self.failure?() }
    }
  }
  private func start(_ servers: [PaMap]) throws {
    let cfg = RTCConfiguration()
    cfg.sdpSemantics = .unifiedPlan
    cfg.iceServers = servers.flatMap { entry -> [RTCIceServer] in
      let urls = entry["urls"] as? [String] ?? [entry["urls"] as? String ?? ""]
      return urls.filter { $0.hasPrefix("stun:") }.map { RTCIceServer(urlStrings: [$0]) }
    }
    let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    guard
      let peer = PaCallRuntime.shared.factory.peerConnection(
        with: cfg, constraints: constraints, delegate: self),
      let channel = peer.dataChannel(
        forLabel: "pa-hub-v2", configuration: RTCDataChannelConfiguration())
    else { throw PaFailure.offline }
    pc = peer
    dc = channel
    channel.delegate = self
    peer.offer(for: constraints) { [weak self] sdp, err in
      self?.post { me in
        guard let sdp, err == nil else { throw PaFailure.invalid }
        me.pc?.setLocalDescription(sdp) { [weak me] err in
          me?.post { owner in
            if err != nil { throw PaFailure.invalid }
            try owner.signal?([
              "t": "rtc.offer", "sessionId": owner.id, "kind": "hub", "sdp": sdp.sdp,
            ])
          }
        }
      }
    }
  }
  func receive(_ env: PaMap) throws {
    switch env["t"] as? String {
    case "rtc.ice_servers": try start(env["iceServers"] as? [PaMap] ?? [])
    case "rtc.answer":
      pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: try env.required("sdp"))) {
        [weak self] error in
        self?.post { me in
          if error != nil { throw PaFailure.invalid }
          me.answered = true
          for c in me.pending { me.pc?.add(c) { _ in } }
          me.pending.removeAll()
        }
      }
    case "rtc.ice":
      let c = RTCIceCandidate(
        sdp: try env.required("candidate"),
        sdpMLineIndex: (env["sdpMLineIndex"] as? NSNumber)?.int32Value ?? 0,
        sdpMid: env["sdpMid"] as? String)
      if answered { pc?.add(c) { _ in } } else { pending.append(c) }
    case "rtc.close": failure?()
    default: break
    }
  }
  func close() {
    closed = true
    dc?.delegate = nil
    dc?.close()
    dc = nil
    pc?.delegate = nil
    pc?.close()
    pc = nil
  }
  private func transmit(_ data: Data) throws {
    guard dc?.sendData(RTCDataBuffer(data: data, isBinary: true)) == true else {
      throw PaFailure.offline
    }
  }
  func send(_ data: Data) throws { try transmit(noise.encrypt(data)) }
  func dataChannelDidChangeState(_ channel: RTCDataChannel) {
    let state = channel.readyState
    post { me in
      if state == .open { try me.transmit(me.noise.initiate(deviceID: me.device)) }
      if state == .closed { me.failure?() }
    }
  }
  func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
    post { me in
      if me.established {
        try me.incoming?(me.noise.decrypt(buffer.data))
      } else {
        try me.noise.finish(buffer.data)
        me.established = true
        try me.ready?()
      }
    }
  }
  func peerConnection(_ pc: RTCPeerConnection, didGenerate c: RTCIceCandidate) {
    post { me in
      try me.signal?([
        "t": "rtc.ice", "sessionId": me.id, "sdpMid": c.sdpMid ?? "",
        "sdpMLineIndex": c.sdpMLineIndex, "candidate": c.sdp,
      ])
    }
  }
  func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceConnectionState) {
    if state == .failed || state == .closed || state == .disconnected { post { $0.failure?() } }
  }
  func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCSignalingState) {}
  func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
  func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
  func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
  func peerConnection(_ pc: RTCPeerConnection, didChange state: RTCIceGatheringState) {}
  func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
  func peerConnection(_ pc: RTCPeerConnection, didOpen channel: RTCDataChannel) {}
}
