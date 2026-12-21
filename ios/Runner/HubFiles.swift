import Foundation

/// Files have their own durable acknowledgement, independent of the path and of chat.
final class HubFiles {
  private let staging = DispatchQueue(label: "dev.paopen.hub.staging", qos: .utility)
  private var invalidated = false
  private var importing = Set<String>()
  private let queue: DispatchQueue
  private let binding: PaBinding
  private let folder: URL
  private let index: URL
  private let fm = FileManager.default
  private var jobs: [PaMap] = []
  private var pending: (id: String, job: String, method: String)?
  private var active = false
  private var offered = ""
  var send: ((PaMap) throws -> Void)?
  var publish: ((String, [String: String]) throws -> Void)?

  init(_ binding: PaBinding, queue: DispatchQueue) throws {
    self.queue = queue
    self.binding = binding
    guard UUID(uuidString: binding.scope) != nil else { throw PaFailure.invalid }
    folder = try fm.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
    )
    .appendingPathComponent("Hub").appendingPathComponent(binding.scope)
    index = folder.appendingPathComponent("queue.json")
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    if fm.fileExists(atPath: index.path) {
      guard let rows = try JSONSerialization.jsonObject(with: Data(contentsOf: index)) as? [PaMap]
      else { throw PaFailure.store }
      jobs = rows
    }
    if let group = Self.group {
      try Data(binding.scope.utf8).write(
        to: group.appendingPathComponent("scope"), options: .atomic)
    }
  }

  private static var group: URL? {
    FileManager.default.containerURL(
      forSecurityApplicationGroupIdentifier: "group.dev.paopen.paMobile")
  }

  func forget() {
    invalidated = true
    disconnect()
    if let group = Self.group {
      try? fm.removeItem(at: group.appendingPathComponent("scope"))
      try? fm.removeItem(at: group.appendingPathComponent(binding.scope))
    }
    try? fm.removeItem(at: folder)
  }

  func importShares() {
    guard let share = Self.group?.appendingPathComponent(binding.scope),
      let files = try? fm.contentsOfDirectory(at: share, includingPropertiesForKeys: nil)
    else { return }
    for manifest in files where manifest.pathExtension == "json" {
      do {
        let id = manifest.deletingPathExtension().lastPathComponent
        guard UUID(uuidString: id) != nil else { continue }
        let meta = try PaMap.decode(Data(contentsOf: manifest))
        let url = share.appendingPathComponent(id)
        if !jobs.contains(where: { $0["id"] as? String == id }) {
          var part = meta
          part["path"] = url.path
          guard importing.insert(id).inserted else { continue }
          enqueue(["destination": "device.inbox", "parts": [part]], id: id) { [weak self] result in
            self?.importing.remove(id)
            if case .success = result {
              try? self?.fm.removeItem(at: url)
              try? self?.fm.removeItem(at: manifest)
            }
          }
          continue
        }
        try? fm.removeItem(at: url)
        try fm.removeItem(at: manifest)
      } catch { continue }
    }
  }

  private func save() throws {
    try JSONSerialization.data(withJSONObject: jobs).write(to: index, options: .atomic)
  }
  private func parts(_ job: PaMap) -> [PaMap] { job["parts"] as? [PaMap] ?? [] }
  private func url(_ part: PaMap) throws -> URL {
    let id = try part.required("id")
    guard UUID(uuidString: id) != nil else { throw PaFailure.invalid }
    return folder.appendingPathComponent(id)
  }
  private func clean(_ job: PaMap) { for p in parts(job) { try? fm.removeItem(at: url(p)) } }
  func enqueue(
    _ args: PaMap, id: String = UUID().uuidString, done: @escaping (Result<String, Error>) -> Void
  ) {
    staging.async { [self] in
      let staged = Result { try stage(args, id: id) }
      queue.async { [self] in
        do {
          let row = try staged.get()
          guard !invalidated else {
            clean(row)
            throw PaFailure.stale
          }
          jobs.append(row)
          do { try save() } catch {
            jobs.removeLast()
            clean(row)
            throw error
          }
          kick()
          done(.success(id))
        } catch { done(.failure(error)) }
      }
    }
  }

  private func stage(_ args: PaMap, id: String) throws -> PaMap {
    var row = args
    var items: [PaMap] = []
    do {
      if let download = args["download"] as? String {
        guard download.range(of: "^[a-zA-Z0-9_-]{1,64}$", options: .regularExpression) != nil,
          let size = args["size"] as? Int, size >= 0, size <= 1_073_741_824
        else { throw PaFailure.invalid }
        items = [["id": id, "name": args["name"] as? String ?? "file", "size": size, "offset": 0]]
      } else {
        guard (1...20).contains(parts(args).count) else { throw PaFailure.invalid }
        for var part in parts(args) {
          let source = URL(fileURLWithPath: try part.required("path"))
          let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
          guard let size, size <= 1_073_741_824 else { throw PaFailure.invalid }
          part.removeValue(forKey: "path")
          part["id"] = UUID().uuidString
          part["size"] = size
          part["offset"] = 0
          try fm.copyItem(at: source, to: url(part))
          items.append(part)
        }
      }
      row["parts"] = items
      row["index"] = 0
      row["id"] = id
      row["state"] = "queued"
      return row
    } catch {
      clean(["parts": items])
      throw error
    }
  }
  func list() throws -> String {
    let result: [PaMap] = jobs.reversed().map { job in
      let items = parts(job)
      var out = job
      out["parts"] = nil
      out["message"] = nil
      out["name"] = items.first?["name"] ?? "file"
      out["size"] = items.reduce(0) { $0 + ($1["size"] as? Int ?? 0) }
      out["progress"] = items.reduce(0) { $0 + ($1["offset"] as? Int ?? 0) }
      out["download"] = job["download"] != nil
      return out
    }
    return String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self)
  }
  func action(_ args: PaMap) throws -> URL? {
    let id = try args.required("id")
    guard let i = jobs.firstIndex(where: { $0["id"] as? String == id }) else {
      throw PaFailure.invalid
    }
    let job = jobs[i]
    let op = try args.required("action")
    if ["share", "open", "save"].contains(op) {
      guard job["state"] as? String == "committed", job["download"] != nil,
        let part = parts(job).first
      else { throw PaFailure.invalid }
      let file = try url(part)
      var name = URL(fileURLWithPath: try part.required("name")).lastPathComponent
      if ["", ".", "..", "/"].contains(name) { name = "file" }
      let dir = folder.appendingPathComponent("export-" + id)
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      let out = dir.appendingPathComponent(name)
      if !fm.fileExists(atPath: out.path) { try fm.linkItem(at: file, to: out) }
      return out
    }
    if ["committed", "cancelled", "cancelling"].contains(job["state"] as? String ?? "") {
      return nil
    }
    switch op {
    case "pause": jobs[i]["state"] = "paused"
    case "resume":
      jobs[i]["state"] = "queued"
      jobs[i]["error"] = nil
    case "cancel":
      jobs[i]["state"] =
        job["download"] != nil || job["index"] as? Int == parts(job).count
        ? "cancelled" : "cancelling"
    default: throw PaFailure.invalid
    }
    try save()
    if op == "cancel" { clean(job) }
    offered = ""
    kick()
    return nil
  }

  func disconnect() {
    active = false
    pending = nil
    offered = ""
  }
  func online() {
    active = true
    kick()
  }
  private func kick() { queue.async { [weak self] in self?.pump() } }
  private func failed(_ i: Int, _ error: String) {
    pending = nil
    offered = ""
    jobs[i]["error"] = error
    if jobs[i]["state"] as? String == "cancelling" {
      queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.pump() }
    } else {
      jobs[i]["state"] = "failed"
      try? save()
      kick()
    }
  }
  private func pump() {
    guard active, pending == nil,
      let i = jobs.firstIndex(where: {
        ["queued", "sending", "cancelling"].contains($0["state"] as? String ?? "")
      })
    else { return }
    do { try step(i) } catch { failed(i, "io") }
  }

  private func step(_ i: Int) throws {
    let job = jobs[i]
    let items = parts(job)
    guard let n = job["index"] as? Int else { throw PaFailure.store }
    if n == items.count {
      if var msg = job["message"] as? PaMap {
        var local: [String: String] = [:]
        msg["attachments"] = try items.map { part -> PaMap in
          let ref = try part.required("ref")
          let mime = try part.required("mime")
          local[ref] = try url(part).path
          return [
            "id": ref,
            "kind": mime.hasPrefix("image/")
              ? "image" : mime.hasPrefix("audio/") ? "voice" : "file", "mime": mime,
            "name": try part.required("name"),
          ]
        }
        try publish?(msg.encoded(), local)
      }
      jobs[i]["state"] = "committed"
      try save()
      if job["message"] == nil && job["download"] == nil { clean(job) }
      kick()
      return
    }
    let part = items[n]
    let id = try part.required("id")
    guard let size = part["size"] as? Int, let start = part["offset"] as? Int else {
      throw PaFailure.invalid
    }
    let request = "file-" + UUID().uuidString
    var env: PaMap = ["id": request, "t": "http.req", "path": "/pa-app/files/hub/" + id]
    var headers = ["Authorization": "Bearer " + binding.token]
    let method: String
    if job["state"] as? String == "cancelling" {
      method = "DELETE"
    } else if let ref = job["download"] as? String {
      method = "GET"
      env["path"] = "/pa-app/files/" + ref
      if size > 0 { headers["Range"] = "bytes=\(start)-\(min(size-1,start+262143))" }
    } else if offered != id {
      method = "POST"
      headers["X-File-Size"] = String(size)
      headers["X-File-Destination"] = try job.required("destination")
      headers["X-File-Name"] = try part.required("name").addingPercentEncoding(
        withAllowedCharacters: .alphanumerics)
      headers["Content-Type"] = try part.required("mime")
    } else {
      method = "PUT"
      let file = try FileHandle(forReadingFrom: url(part))
      defer { try? file.close() }
      try file.seek(toOffset: UInt64(start))
      guard let bytes = try file.read(upToCount: min(size - start, 262144)), !bytes.isEmpty else {
        throw PaFailure.store
      }
      env["bodyB64"] = bytes.base64EncodedString()
      headers["X-File-Offset"] = String(start)
    }
    env["method"] = method
    env["headers"] = headers
    if method != "DELETE" { jobs[i]["state"] = "sending" }
    pending = (request, try job.required("id"), method)
    try send?(env)
    queue.asyncAfter(deadline: .now() + 30) { [weak self] in
      guard let self, self.pending?.id == request else { return }
      if ["cancelled", "paused", "queued"].contains(self.jobs[i]["state"] as? String ?? "") {
        self.pending = nil
        self.kick()
      } else {
        self.failed(i, "timeout")
      }
    }
  }

  func receive(_ env: PaMap) {
    guard let req = pending, req.id == env["id"] as? String,
      let i = jobs.firstIndex(where: { $0["id"] as? String == req.job })
    else { return }
    pending = nil
    do {
      let state = jobs[i]["state"] as? String
      let status = env["status"] as? Int ?? 0
      let data = Data(base64Encoded: env["bodyB64"] as? String ?? "") ?? Data()
      if req.method == "DELETE" {
        guard [200, 404, 410].contains(status) else {
          failed(i, "http_\(status)")
          return
        }
        jobs[i]["state"] =
          (try? PaMap.decode(data)["state"] as? String) == "committed" ? "committed" : "cancelled"
      } else {
        guard state == "sending" else {
          kick()
          return
        }
        guard status == 200 || status == 206 else {
          failed(i, "http_\(status)")
          return
        }
        var items = parts(jobs[i])
        guard let n = jobs[i]["index"] as? Int, let size = items[n]["size"] as? Int,
          let start = items[n]["offset"] as? Int
        else { throw PaFailure.store }
        let complete: Bool
        if req.method == "GET" {
          let end = start + data.count
          let range = (env["headers"] as? PaMap)?["content-range"] as? String
          guard end <= size,
            size == 0
              || (!data.isEmpty && status == 206 && range == "bytes \(start)-\(end-1)/\(size)")
          else { throw PaFailure.invalid }
          let path = try url(items[n])
          if start == 0 { try Data().write(to: path) }
          let file = try FileHandle(forWritingTo: path)
          defer { try? file.close() }
          guard try file.seekToEnd() >= UInt64(start) else { throw PaFailure.store }
          try file.seek(toOffset: UInt64(start))
          try file.write(contentsOf: data)
          try file.truncate(atOffset: UInt64(end))
          try file.synchronize()
          items[n]["offset"] = end
          complete = end == size
        } else {
          let body = try PaMap.decode(data)
          guard let offset = body["offset"] as? Int, (0...size).contains(offset) else {
            throw PaFailure.invalid
          }
          offered = try items[n].required("id")
          items[n]["offset"] = offset
          items[n]["ref"] = try body.required("id")
          complete = body["state"] as? String == "committed"
        }
        if complete {
          offered = ""
          jobs[i]["index"] = n + 1
        }
        jobs[i]["parts"] = items
      }
      try save()
      kick()
    } catch { failed(i, "io") }
  }
}
