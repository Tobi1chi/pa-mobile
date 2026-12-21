import BackgroundTasks
import Flutter
import UIKit
import UserNotifications

/// Single owner shared by background wakes, the foreground scene, and CallKit.
final class PaRuntime {
  static let shared = PaRuntime()
  static let refreshID = "dev.paopen.paMobile.refresh"
  private let queue = DispatchQueue(label: "dev.paopen.runtime")
  private var connection: PaTransport?
  private var channel: FlutterMethodChannel?
  private var windows: [UUID: (UIBackgroundFetchResult) -> Void] = [:]
  private var activeScope: String?
  private var sceneActive = false
  private let calls = PaIncomingCalls()
  private let media = PaCallRuntime.shared

  func launch() {
    NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: nil,
                                           queue: .main) { [self] _ in foreground(true) }
    NotificationCenter.default.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil,
                                           queue: .main) { [self] _ in foreground(false) }
    BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshID, using: .main) { [self] task in
      let id = UUID()
      task.expirationHandler = { DispatchQueue.main.async { self.finish(id, .failed) } }
      refresh(id) { result in task.setTaskCompleted(success: result != .failed) }
    }
    media.send = { [weak self] packet in self?.send(packet) }
    media.capture = { [weak self] bytes in
      self?.queue.async { [weak self] in self?.connection?.capture(bytes) }
    }
    media.onEnd = { [weak self] in
      self?.calls.ended()
      self?.pauseIfIdle()
    }
    calls.respond = { [weak self] scope, key, answer, done in
      self?.respond(scope: scope, key: key, answer: answer, done: done)
    }
    calls.idle = { [weak self] in self?.pauseIfIdle() }
    calls.handled = { [weak self] scope, key, answer in
      self?.queue.async { [weak self] in
        guard let link = self?.connection, link.binding.scope == scope else { return }
        do {
          try link.inbox.callHandled(key, answer: answer)
          link.event?(["kind": "callHandled", "key": key])
        } catch { return }
      }
    }
    calls.start()
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    media.register(messenger: messenger)
    let channel = FlutterMethodChannel(name: "dev.paopen.pa_mobile/runtime", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [self] call, result in
      let args = call.arguments as? PaMap ?? [:]
      if call.method == "packSound" {
        queue.async {
          let name = PaPackSound.prepare(group: args["group"] as? String ?? "", path: args["path"] as? String)
          DispatchQueue.main.async { result(name) }
        }
        return
      }
      let previousScope = activeScope
      switch call.method {
      case "bind": activeScope = args["scope"] as? String
      case "unbind","handoff": activeScope = nil
      default: break
      }
      if call.method == "unbind" || call.method == "handoff" || (previousScope != nil && activeScope != previousScope) {
        calls.ended()
        media.disconnect()
      }
      queue.async {
        do {
          if ["hubStatus","hubEnabled","listFiles","queueFiles","downloadFile","fileAction"].contains(call.method) {
            guard let link=self.connection, link.binding.scope==args["scope"] as? String else {throw PaFailure.stale}
            var value:Any?
            switch call.method {
            case "hubStatus":value=try link.status(args["diagnose"] as? Bool == true)
            case "hubEnabled":link.setHub(args["enabled"] as? Bool == true)
            case "listFiles":value=try link.files.list()
            case "queueFiles","downloadFile":
              link.files.enqueue(args) { outcome in
                DispatchQueue.main.async {
                  switch outcome {
                  case .success(let id):result(id)
                  case .failure:result(FlutterError(code:"stage",message:"文件无法暂存",details:nil))
                  }
                }
              }
              return
            case "fileAction":
              if let url=try link.files.action(args) {
                DispatchQueue.main.async {self.present(url,action:args["action"] as? String,result:result)}
                return
              }
            default: break
            }
            let response=value
            DispatchQueue.main.async {result(response)}
            return
          }
          try self.command(call.method, args)
          DispatchQueue.main.async {
            if call.method == "bind" {
              self.scheduleRefresh()
              self.pauseIfIdle()
            } else if call.method == "unbind" || call.method == "handoff" {
              BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
              self.finishAll(.noData)
            }
            result(nil)
          }
        } catch {
          let code = (error as? PaFailure)?.rawValue ?? "invalid"
          DispatchQueue.main.async { result(FlutterError(code: code, message: "同步操作未完成", details: nil)) }
        }
      }
    }
  }

  private var preview:UIDocumentInteractionController?
  private func present(_ url:URL, action:String?,result:FlutterResult) {
    guard let scene=UIApplication.shared.connectedScenes.compactMap({$0 as? UIWindowScene}).first(where:{$0.activationState == .foregroundActive}),
      var root=scene.windows.first(where:{$0.isKeyWindow})?.rootViewController else {
      result(FlutterError(code:"unavailable",message:"请在前台打开",details:nil));return
    }
    while let next=root.presentedViewController {root=next}
    let anchor=CGRect(x:root.view.bounds.midX,y:root.view.bounds.midY,width:1,height:1)
    if action=="open" {
      preview=UIDocumentInteractionController(url:url)
      if preview?.presentOptionsMenu(from:anchor,in:root.view,animated:true)==true {result(nil);return}
    }
    let picker:UIViewController = action=="save" ? UIDocumentPickerViewController(forExporting:[url],asCopy:true) : UIActivityViewController(activityItems:[url],applicationActivities:nil)
    picker.popoverPresentationController?.sourceView=root.view
    picker.popoverPresentationController?.sourceRect=anchor
    root.present(picker,animated:true)
    result(nil)
  }

  private func command(_ method: String, _ args: PaMap) throws {
    if method == "handoff" {
      connection?.pause()
      connection = nil
      try PaBinding.forget()
      return
    }
    if method == "unbind" {
      connection?.pause()
      connection?.files.forget()
      connection = nil
      try PaBinding.forget()
      return
    }
    if method == "bind" {
      let binding = try JSONDecoder().decode(PaBinding.self, from: JSONSerialization.data(withJSONObject: args))
      let transport = try install(binding)
      try binding.save()
      transport.foreground = args["foreground"] as? Bool == true
      transport.replay()
      if transport.foreground { transport.resume() }
      return
    }
    guard let link = connection, link.binding.scope == args["scope"] as? String else { throw PaFailure.stale }
    switch method {
    case "retry": link.retry()
    case "visibility":
      link.foreground = args["foreground"] as? Bool == true
      if link.foreground { link.resume() }
    case "enqueue":
      try link.enqueue(args.required("frame"), local: args["local"] as? [String: String] ?? [:])
    case "dismiss":
      try link.inbox.dismiss(args.required("key"))
    case "envelope":
      try link.send(PaMap.decode(Data(args.required("data").utf8)))
    default: throw PaFailure.invalid
    }
  }

  private func install(_ binding: PaBinding) throws -> PaTransport {
    if let link = connection, link.binding.scope == binding.scope,
       link.binding.dbPath == binding.dbPath, link.binding.token == binding.token { return link }
    connection?.pause()
    connection?.files.forget()
    connection = nil
    let link = try PaTransport(binding, queue: queue)
    connection = link
    let scope = binding.scope
    link.mediaPath = { [weak self] active in
      DispatchQueue.main.async {
        if self?.activeScope == scope { self?.media.transport(active) }
      }
    }
    link.mediaPacket = { [weak self] tag, bytes in
      DispatchQueue.main.async {
        guard self?.activeScope == scope else { return }
        if tag == 8 { self?.media.play(bytes) }
        else { HubBrowser.shared.frame(bytes) }
      }
    }
    link.event = { [weak self] info in
      DispatchQueue.main.async {
        guard let self, self.activeScope == scope else { return }
        if info["kind"] as? String == "envelope", let raw = info["data"] as? String,
           let packet = try? PaMap.decode(Data(raw.utf8)),
           self.calls.receive(packet) || self.media.receive(packet) { return }
        self.channel?.invokeMethod("event", arguments: info.merging(["scope": scope]) { _, new in new })
      }
    }
    link.notify = { [weak self, weak link] frame in
      guard let link else { return }
      self?.notify(frame, inbox: link.inbox, scope: scope)
    }
    link.synced = { [weak self] changed in
      DispatchQueue.main.async {
        guard let self, self.activeScope == scope else { return }
        self.finishAll(changed ? .newData : .noData)
      }
    }
    link.onDisconnect = { [weak self, weak link] in
      guard let id = link?.voiceSessionID else { return }
      link?.voiceSessionID = nil
      DispatchQueue.main.async {
        if self?.activeScope == scope { self?.media.disconnect(sessionID: id) }
      }
    }
    return link
  }

  func foreground(_ active: Bool) {
    sceneActive = active
    if active {
      queue.async { self.connection?.resume() }
    } else {
      pauseIfIdle()
      if activeScope != nil { scheduleRefresh() }
    }
  }

  private func pauseIfIdle() {
    guard !sceneActive, windows.isEmpty, !media.active, !calls.active else { return }
    queue.async { self.connection?.pause() }
  }

  private func scheduleRefresh() {
    let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    try? BGTaskScheduler.shared.submit(request)
  }

  func refresh(_ id: UUID = UUID(), completion: @escaping (UIBackgroundFetchResult) -> Void) {
    windows[id] = completion
    DispatchQueue.main.asyncAfter(deadline: .now() + 23) {
      if self.windows[id] != nil { self.finish(id, .failed) }
    }
    if windows.count > 1 { return }
    queue.async {
      do {
        guard let binding = try PaBinding.load() else {
          DispatchQueue.main.async { self.finishAll(.noData) }
          return
        }
        let link = try self.install(binding)
        DispatchQueue.main.async {
          if self.activeScope == nil { self.activeScope = binding.scope }
          self.scheduleRefresh()
        }
        link.resume(backgroundSync: true)
      } catch {
        DispatchQueue.main.async { self.finishAll(.failed) }
      }
    }
  }

  private func finish(_ id: UUID, _ result: UIBackgroundFetchResult) {
    windows.removeValue(forKey: id)?(result)
    pauseIfIdle()
  }

  private func finishAll(_ result: UIBackgroundFetchResult) {
    let callbacks = windows.values
    windows.removeAll()
    for done in callbacks { done(result) }
    pauseIfIdle()
  }

  private func send(_ packet: PaMap) {
    let scope = activeScope
    guard let id = (packet["sessionId"] ?? packet["id"]) as? String else { return }
    queue.async {
      guard let link = self.connection, link.binding.scope == scope else { return }
      do {
        try link.send(packet)
        if packet["t"] as? String == "media.open" { link.voiceSessionID = id }
        if packet["t"] as? String == "media.close", link.voiceSessionID == id { link.voiceSessionID = nil }
      } catch {
        DispatchQueue.main.async { if self.activeScope == scope { self.media.disconnect(sessionID: id) } }
      }
    }
  }

  private func respond(scope: String, key: String, answer: Bool, done: @escaping (String?) -> Void) {
    refresh { [self] result in
      guard result != .failed, activeScope == scope else { done(nil); return }
      let id = UUID().uuidString
      calls.pending(id: id, done: done)
      queue.async {
        guard let link = self.connection, link.binding.scope == scope, link.online else { return }
        let body: PaMap = ["key": key, "answer": answer]
        do {
          try link.send(["t": "http.req", "id": id, "method": "POST", "path": "/pa-app/call",
                         "headers": ["Authorization": "Bearer " + link.binding.token,
                                     "content-type": "application/json"],
                         "bodyB64": try JSONSerialization.data(withJSONObject: body).base64EncodedString()])
        } catch {
          DispatchQueue.main.async { self.calls.failed(id: id) }
        }
      }
    }
  }

  private func notify(_ frame: PaMap, inbox: PaInbox, scope: String) {
    guard let key = frame["key"] as? String else { return }
    // Matches notificationIdFor in Dart so both sides cancel the same entry.
    let id = key.utf16.reduce(UInt32(0x811c9dc5)) { (($0 ^ UInt32($1)) &* 0x01000193) & 0x7fffffff }
    let center = UNUserNotificationCenter.current()
    if frame["t"] as? String == "approval-state" {
      center.removeDeliveredNotifications(withIdentifiers: [String(id)])
      center.removePendingNotificationRequests(withIdentifiers: [String(id)])
      return
    }
    let approval = frame["t"] as? String == "approval"
    let call = paDate(frame["callExpiresAt"])
    let expiry = call ?? paDate(frame["expiresAt"])
    let age = Date().timeIntervalSince(paDate(frame["at"]) ?? Date())
    let tier = approval ? 3 : (frame["kind"] as? String == "reply" ? 2 : frame["tier"] as? Int ?? 2)
    guard tier > 1, age <= 3600, (expiry ?? .distantFuture) > Date() else { return }
    let raw = (try? inbox.meta("notify.prefs")) ?? "{}"
    let prefs = (try? PaMap.decode(Data(raw.utf8))) ?? [:]
    if call != nil, frame["callTone"] as? String != "urgent" {
      let pause = paDate(try? inbox.meta("ui.pause-gentle-until"))
      if (try? inbox.meta("ui.call-frequency")) == "0" || (pause ?? .distantPast) > Date() { return }
    }
    if let call, age <= 300, prefs["call"] as? Bool != false {
      DispatchQueue.main.async {
        if self.activeScope == scope { self.calls.incoming(scope: scope, key: key, expiry: call) {} }
      }
      return
    }
    let ring = tier >= 3 && prefs["ring"] as? Bool != false
    guard ring || prefs["silent"] as? Bool != false else { return }
    let content = UNMutableNotificationContent()
    content.title = approval ? "PA 等你确认" : "PA"
    content.body = approval ? "有一项审批待处理" : "收到一条新消息"
    if ring, let name = PaPackSound.notificationName(group: "3", inbox: inbox) {
      content.sound = UNNotificationSound(named: UNNotificationSoundName(rawValue: name))
    }
    let payload: PaMap = ["key": key, "approval": approval, "call": call != nil]
    content.userInfo = ["NotificationId": Int(id), "presentAlert": false, "presentSound": false,
                        "presentBadge": false, "payload": (try? payload.encoded()) ?? ""]
    center.add(UNNotificationRequest(identifier: String(id), content: content, trigger: nil),
               withCompletionHandler: nil)
  }
}
