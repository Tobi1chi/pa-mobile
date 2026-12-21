import AVFoundation
import Flutter
import VideoToolbox

/// The peer and microphone belong to the process, including a CallKit answer
/// before a Flutter view is attached. Signaling shares the paired Noise tunnel.
final class PaCallRuntime {
  static let shared = PaCallRuntime()
  var send: (([String: Any]) -> Void)?
  var onEnd: (() -> Void)?
  var active: Bool { peer != nil }
  private var peer: PaVoicePeer?
  private var channel: FlutterMethodChannel?
  var capture: ((Data) -> Void)?
  private var ready = false

  func transport(_ active: Bool) {
    ready = active
    peer?.path(active)
  }
  func activate(_ active: Bool) { peer?.activate(active) }
  func play(_ frame: Data) { peer?.pcm.play(frame) }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "dev.paopen.pa_mobile/call", binaryMessenger: messenger)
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
          AVAudioSession.sharedInstance().recordPermission == .granted
        else {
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

  func start(
    ticket: String, sessionId: String = "voice-" + UUID().uuidString, callKit: Bool = false
  ) {
    guard peer == nil else { return }
    guard AVAudioSession.sharedInstance().recordPermission == .granted, send != nil else {
      onEnd?()
      return
    }
    let call = PaVoicePeer(id: sessionId, ticket: ticket, callKit: callKit)
    call.pcm.output = capture
    peer = call
    call.state = { [weak self] snapshot in self?.channel?.invokeMethod("state", arguments: snapshot)
    }
    call.signal = { [weak self] envelope in self?.send?(envelope) }
    call.finished = { [weak self] in
      self?.peer = nil
      self?.onEnd?()
    }
    call.begin()
    call.path(ready)
  }

  func receive(_ envelope: [String: Any]) -> Bool {
    guard let peer, (envelope["sessionId"] as? String ?? envelope["id"] as? String) == peer.id
    else { return false }
    switch envelope["t"] as? String {
    case "media.opened": peer.opened()
    case "media.event": if let text = envelope["data"] as? String { peer.message(text) }
    case "media.close": peer.end("语音通道已断开", signalClose: false)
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

private final class PaVoicePeer {
  let id: String
  let ticket: String
  let pcm: CallAudio
  let callKit: Bool
  private var activated = false
  private var attached = false
  private var requested = false
  var state: (([String: Any]) -> Void)?
  var signal: (([String: Any]) -> Void)?
  var finished: (() -> Void)?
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

  init(id: String, ticket: String, callKit: Bool) {
    self.id = id
    self.ticket = ticket
    self.callKit = callKit
    self.pcm = CallAudio(id: id)
  }

  func snapshot(_ notice: String? = nil) -> [String: Any] {
    var view: [String: Any] = [
      "id": id, "phase": phase, "muted": muted, "speakerphone": speaker,
      "controls": controls.map { $0.1 },
    ]
    view["startedAt"] = connectedAt
    view["notice"] = notice
    return view
  }

  func begin() {
    state?(snapshot())
    deadline(25)
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth])
      if !callKit {
        try session.setActive(true)
        activated = true
      }
    } catch { end("无法获取通话音频") }
  }

  func level(_ result: @escaping FlutterResult) { result(pcm.peak) }

  private func deadline(_ seconds: TimeInterval) {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
      self?.end("语音连接超时")
    }
  }

  func path(_ active: Bool) {
    guard phase != "ended" else { return }
    if !requested {
      guard active else { return }
      requested = true
      signal?(["t": "media.open", "kind": "voice", "sessionId": id, "voiceTicket": ticket])
      return
    }
    if disconnected == !active { return }
    disconnected = !active
    reconnectTimer?.invalidate()
    if disconnected {
      reconnectTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in
        self?.end("通话重连超时")
      }
    }
    updatePhase()
  }

  func opened() {
    attached = true
    if activated { activate(true) }
  }
  func activate(_ value: Bool) {
    activated = value
    if !value {
      pcm.pause()
      updatePhase()
      return
    }
    guard attached else { return }
    do {
      try pcm.start()
      try AVAudioSession.sharedInstance().overrideOutputAudioPort(speaker ? .speaker : .none)
      updatePhase()
    } catch { end("无法启动通话音频") }
  }

  private func updatePhase() {
    if disconnected || voiceState == "reconnecting" {
      phase = "reconnecting"
    } else if voiceState == "live", activated, attached {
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
    guard let obj = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
      return
    }
    switch obj["type"] as? String {
    case "mute":
      muted = obj["muted"] as? Bool == true
      pcm.mute(muted)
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
    if requested { signal?(["t": "media.control", "sessionId": id, "data": text]) }
  }
  func message(_ text: String) {
    guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
      let type = obj["type"] as? String
    else { return }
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
      if level == "error" || (level == "warn" && self.connectedAt == nil && self.errorNotice == nil)
      {
        self.errorNotice = obj["text"] as? String
      }
    default: return
    }
    self.controls.removeAll { $0.0 == key }
    self.controls.append((key, text))
    if key == "state" { self.updatePhase() } else { self.state?(self.snapshot()) }
  }
  func end(_ notice: String? = nil, signalClose: Bool = true, local: Bool = false) {
    guard phase != "ended" else { return }
    let message = errorNotice ?? notice ?? (connectedAt == nil ? "语音尚未接通，连接已关闭" : nil)
    timer?.invalidate()
    reconnectTimer?.invalidate()
    pcm.close()
    if !callKit {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    phase = "ended"
    controls.removeAll()
    state?(snapshot(local ? nil : message))
    if signalClose && requested { signal?(["t": "media.close", "sessionId": id]) }
    finished?()
  }
}

private final class CallAudio {
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
  private let prefix: Data
  private var installed = false
  private var queued = 0
  private var muted = false
  private(set) var peak = 0.0
  var output: ((Data) -> Void)?

  init(id: String) { prefix = Data([UInt8(id.utf8.count)]) + Data(id.utf8) }

  func start() throws {
    if !installed {
      let mic = engine.inputNode
      try mic.setVoiceProcessingEnabled(true)
      engine.attach(player)
      engine.connect(player, to: engine.mainMixerNode, format: format)
      let source = mic.outputFormat(forBus: 0)
      guard source.sampleRate > 0, let converter = AVAudioConverter(from: source, to: format) else {
        throw PaFailure.invalid
      }
      var pending = Data()
      let format = self.format
      mic.installTap(onBus: 0, bufferSize: 960, format: source) { [weak self] input, _ in
        let capacity =
          AVAudioFrameCount(ceil(Double(input.frameLength) * 48000 / source.sampleRate)) + 32
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
          return
        }
        var supplied = false
        var error: NSError?
        converter.convert(to: buffer, error: &error) { _, status in
          if supplied {
            status.pointee = .noDataNow
            return nil
          }
          supplied = true
          status.pointee = .haveData
          return input
        }
        guard error == nil, let samples = buffer.floatChannelData?[0] else { return }
        var level: Float = 0
        for i in 0..<Int(buffer.frameLength) {
          let value = min(1, max(-1, samples[i]))
          level = max(level, abs(value))
          withUnsafeBytes(of: Int16(value * 32767).littleEndian) { pending.append(contentsOf: $0) }
        }
        while pending.count >= 1920 {
          let chunk = Data(pending.prefix(1920))
          pending.removeFirst(1920)
          let peak = Double(level)
          DispatchQueue.main.async { [weak self] in
            guard let self, self.installed, !self.muted else { return }
            self.peak = peak
            self.output?(self.prefix + chunk)
          }
        }
      }
      installed = true
    }
    try engine.start()
    player.play()
  }

  func mute(_ value: Bool) {
    muted = value
    peak = 0
  }
  func play(_ frame: Data) {
    guard engine.isRunning, queued < 6, frame.starts(with: prefix) else { return }
    let n = (frame.count - prefix.count) / 2
    guard n > 0,
      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
      let samples = buffer.floatChannelData?[0]
    else { return }
    buffer.frameLength = AVAudioFrameCount(n)
    for i in 0..<n {
      let j = prefix.count + 2 * i
      samples[i] = Float(Int16(bitPattern: UInt16(frame[j]) | UInt16(frame[j + 1]) << 8)) / 32768
    }
    queued += 1
    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in self?.queued -= 1 }
    }
  }
  func pause() { engine.pause() }
  func close() {
    if installed {
      engine.inputNode.removeTap(onBus: 0)
      player.stop()
      installed = false
    }
    engine.stop()
  }
}

final class HubBrowser {
  static let shared = HubBrowser()
  private var channel: FlutterMethodChannel?
  private var screen: BrowserTexture?
  private let decode = DispatchQueue(label: "dev.paopen.video")
  private let slots = DispatchSemaphore(value: 5)

  func register(_ registrar: FlutterApplicationRegistrar) {
    let registry = registrar.textures()
    let channel = FlutterMethodChannel(
      name: "dev.paopen.pa_mobile/browser", binaryMessenger: registrar.messenger())
    self.channel = channel
    channel.setMethodCallHandler { [weak self] method, result in
      guard let self, let args = method.arguments as? PaMap, let id = args["id"] as? String else {
        return result(FlutterMethodNotImplemented)
      }
      if method.method == "close" {
        if self.screen?.id == id {
          self.screen?.close()
          self.screen = nil
        }
        return result(nil)
      }
      guard method.method == "open" else { return result(FlutterMethodNotImplemented) }
      self.screen?.close()
      let screen = BrowserTexture(id, registry: registry, channel: channel)
      self.screen = screen
      result(screen.texture)
    }
  }
  func frame(_ bytes: Data) {
    guard let screen else { return }
    if bytes.isEmpty {
      screen.failed()
      return
    }
    guard bytes.count > 2 else { return }
    let n = Int(bytes[1])
    guard bytes.count > n + 2, String(decoding: bytes[2..<n + 2], as: UTF8.self) == screen.id,
      slots.wait(timeout: .now()) == .success
    else { return }
    decode.async { [slots] in
      defer { slots.signal() }
      screen.decode(Data(bytes.dropFirst(n + 2)))
    }
  }
}

private final class BrowserTexture: NSObject, FlutterTexture {
  let id: String
  private let registry: FlutterTextureRegistry
  private let channel: FlutterMethodChannel
  private let lock = NSLock()
  private var latest: CVPixelBuffer?
  private var active = true
  private var format: CMFormatDescription?
  private var decoder: VTDecompressionSession?
  private(set) var texture: Int64 = -1
  init(_ id: String, registry: FlutterTextureRegistry, channel: FlutterMethodChannel) {
    self.id = id
    self.registry = registry
    self.channel = channel
    super.init()
    texture = registry.register(self)
  }
  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let latest else { return nil }
    return Unmanaged.passRetained(latest)
  }
  func close() {
    active = false
    registry.unregisterTexture(texture)
  }
  deinit { if let decoder { VTDecompressionSessionInvalidate(decoder) } }
  func failed() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.active else { return }
      self.channel.invokeMethod("failed", arguments: self.id)
    }
  }
  private func display(_ image: CVPixelBuffer) {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.active else { return }
      self.lock.lock()
      let first = self.latest == nil
      self.latest = image
      self.lock.unlock()
      self.registry.textureFrameAvailable(self.texture)
      if first { self.channel.invokeMethod("rendered", arguments: self.id) }
    }
  }
  // Annex B access units from FFmpeg use start codes. VideoToolbox accepts
  // length-prefixed NAL units and a separate format description.
  func decode(_ bytes: Data) {
    var units = [Data]()
    var start = 0
    var zeros = 0
    for (i, b) in bytes.enumerated() {
      if b == 1 && zeros >= 2 {
        if start < i - zeros { units.append(Data(bytes[start..<i - zeros])) }
        start = i + 1
      }
      zeros = b == 0 ? zeros + 1 : 0
    }
    if start < bytes.count { units.append(Data(bytes[start...])) }
    if decoder == nil {
      guard let sps = units.first(where: { $0[0] & 31 == 7 }),
        let pps = units.first(where: { $0[0] & 31 == 8 })
      else { return }
      let status = sps.withUnsafeBytes { a in
        pps.withUnsafeBytes { b in
          CMVideoFormatDescriptionCreateFromH264ParameterSets(
            allocator: nil, parameterSetCount: 2,
            parameterSetPointers: [
              a.bindMemory(to: UInt8.self).baseAddress!, b.bindMemory(to: UInt8.self).baseAddress!,
            ],
            parameterSetSizes: [sps.count, pps.count], nalUnitHeaderLength: 4,
            formatDescriptionOut: &format)
        }
      }
      let attrs = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
      guard status == noErr, let format,
        VTDecompressionSessionCreate(
          allocator: nil, formatDescription: format,
          decoderSpecification: nil, imageBufferAttributes: attrs, outputCallback: nil,
          decompressionSessionOut: &decoder) == noErr
      else { return failed() }
    }
    guard let format, let decoder else { return }
    var sample = Data()
    for unit in units where [1, 5, 6].contains(unit[0] & 31) {
      withUnsafeBytes(of: UInt32(unit.count).bigEndian) { sample.append(contentsOf: $0) }
      sample.append(unit)
    }
    var block: CMBlockBuffer?
    var buffer: CMSampleBuffer?
    guard !sample.isEmpty,
      CMBlockBufferCreateWithMemoryBlock(
        allocator: nil, memoryBlock: nil, blockLength: sample.count, blockAllocator: nil,
        customBlockSource: nil, offsetToData: 0, dataLength: sample.count, flags: 0,
        blockBufferOut: &block) == noErr,
      let block,
      sample.withUnsafeBytes({
        CMBlockBufferReplaceDataBytes(
          with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
          dataLength: sample.count)
      }) == noErr,
      CMSampleBufferCreateReady(
        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
        sampleSizeArray: [sample.count],
        sampleBufferOut: &buffer) == noErr, let buffer
    else { return }
    let status = VTDecompressionSessionDecodeFrame(
      decoder, sampleBuffer: buffer, flags: [], infoFlagsOut: nil
    ) {
      [weak self] status, _, image, _, _ in
      if status == noErr, let image { self?.display(image) }
    }
    if status == kVTInvalidSessionErr { failed() }
  }
}
