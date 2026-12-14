import AVFoundation
import CallKit
import Foundation
import PushKit
import WebRTC

/// Push carries an opaque call reference only. The paired tunnel exchanges
/// the user's answer for a one-use ticket. No ticket is accepted from a push.
final class PaIncomingCalls: NSObject, CXProviderDelegate, PKPushRegistryDelegate {
  private struct Ring {
    let scope: String
    let key: String
    let uuid = UUID()
    let expiry: Date
  }

  private let provider: CXProvider
  private let registry = PKPushRegistry(queue: .main)
  private var ring: Ring?
  private var answered = false
  private var response: (id: String, done: (String?) -> Void)?
  private let media = PaCallRuntime.shared
  var active: Bool { ring != nil || response != nil }
  var respond: ((String, String, Bool, @escaping (String?) -> Void) -> Void)?
  var handled: ((String, String, Bool) -> Void)?
  var idle: (() -> Void)?
  private(set) var voipToken: Data?

  override init() {
    let config = CXProviderConfiguration()
    config.supportsVideo = false
    config.supportedHandleTypes = [.generic]
    config.maximumCallGroups = 1
    config.maximumCallsPerCallGroup = 1
    provider = CXProvider(configuration: config)
    super.init()
    provider.setDelegate(self, queue: .main)
  }

  func start() {
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
  }

  func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
    voipToken = credentials.token
  }

  func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
    voipToken = nil
  }

  func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                    for type: PKPushType, completion: @escaping () -> Void) {
    let data = payload.dictionaryPayload
    let binding = try? PaBinding.load()
    let scope = data["scope"] as? String ?? ""
    let key = data["key"] as? String ?? ""
    let valid = binding?.scope == scope && !key.isEmpty
    let expiry = valid ? paDate(data["expiresAt"]) ?? Date.distantPast : Date.distantPast
    incoming(scope: scope, key: key, expiry: expiry, completion: completion)
  }

  func incoming(scope: String, key: String, expiry: Date, completion: @escaping () -> Void) {
    let candidate = Ring(scope: scope, key: key, expiry: expiry)
    let duplicate = ring?.scope == scope && ring?.key == key
    let uuid = duplicate ? ring!.uuid : candidate.uuid
    let available = ring == nil && !media.active && expiry > Date()
    if available { ring = candidate }
    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: "PA")
    update.localizedCallerName = "PA"
    update.supportsGrouping = false
    update.supportsUngrouping = false
    update.supportsHolding = false
    provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
      DispatchQueue.main.async {
        defer { completion() }
        guard let self, !duplicate else { return }
        if !available {
          if error == nil { self.provider.reportCall(with: uuid, endedAt: Date(), reason: .unanswered) }
          return
        }
        guard self.ring?.uuid == uuid else { return }
        if error != nil { self.ring = nil; self.idle?(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, expiry.timeIntervalSinceNow)) {
          if self.ring?.uuid == uuid && !self.answered { self.ended(.unanswered) }
        }
      }
    }
  }

  func pending(id: String, done: @escaping (String?) -> Void) {
    response = (id, done)
    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.failed(id: id) }
  }

  func failed(id: String) {
    guard let waiting = response, waiting.id == id else { return }
    response = nil
    waiting.done(nil)
  }

  func receive(_ packet: PaMap) -> Bool {
    guard let waiting = response, packet["t"] as? String == "http.res",
          packet["id"] as? String == waiting.id else { return false }
    response = nil
    var ticket: String?
    if packet["status"] as? Int == 200 {
      if let ring { handled?(ring.scope, ring.key, answered) }
      if let base64 = packet["bodyB64"] as? String, let data = Data(base64Encoded: base64),
         let body = try? PaMap.decode(data), let url = body["url"] as? String,
         let components = URLComponents(string: url), components.scheme == "https",
         let fragment = components.percentEncodedFragment {
        var token = URLComponents()
        token.percentEncodedQuery = fragment
        ticket = token.queryItems?.first(where: { $0.name == "token" })?.value
      }
    }
    waiting.done(ticket)
    return true
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    guard let ring, ring.uuid == action.callUUID, ring.expiry > Date(), !media.active,
          AVAudioSession.sharedInstance().recordPermission == .granted, let respond else {
      action.fail()
      ended(.failed)
      return
    }
    answered = true
    respond(ring.scope, ring.key, true) { [weak self] ticket in
      guard let self, self.ring?.uuid == ring.uuid, let ticket, !ticket.isEmpty else {
        action.fail()
        if self?.ring?.uuid == ring.uuid { self?.ended(.failed) }
        return
      }
      self.media.start(ticket: ticket)
      action.fulfill()
    }
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    guard let ring, ring.uuid == action.callUUID else { action.fail(); return }
    action.fulfill()
    if answered {
      self.ring = nil
      answered = false
      media.hangup()
      idle?()
    } else {
      respond?(ring.scope, ring.key, false) { [weak self] _ in
        self?.ring = nil
        self?.idle?()
      }
    }
  }

  func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
    if let call = action as? CXCallAction, call.callUUID == ring?.uuid { ended(.failed) }
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
  }

  func providerDidReset(_ provider: CXProvider) {
    ring = nil
    answered = false
    media.hangup()
    idle?()
  }

  func ended(_ reason: CXCallEndedReason = .remoteEnded) {
    guard let current = ring else { return }
    ring = nil
    answered = false
    provider.reportCall(with: current.uuid, endedAt: Date(), reason: reason)
    idle?()
  }
}
