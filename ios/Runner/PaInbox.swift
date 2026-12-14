import Foundation
import SQLite3

typealias PaMap = [String: Any]
enum PaFailure: String, Error {
  case invalid, stale, store, expired, offline, keychain
}

extension Dictionary where Key == String, Value == Any {
  func required(_ field: String) throws -> String {
    guard let value = self[field] as? String, !value.isEmpty else { throw PaFailure.invalid }
    return value
  }

  static func decode(_ data: Data) throws -> PaMap {
    guard let map = try JSONSerialization.jsonObject(with: data) as? PaMap else { throw PaFailure.invalid }
    return map
  }

  func encoded() throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: self), as: UTF8.self)
  }
}

func paDate(_ raw: Any?) -> Date? {
  guard let value = raw as? String else { return nil }
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions.insert(.withFractionalSeconds)
  return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
}

/// Same v1 tables as ThreadStore. The native serial queue owns every message
/// write. BEGIN IMMEDIATE also excludes a concurrent sqflite metadata update.
final class PaInbox {
  private let db: OpaquePointer
  private let scope: String
  private let nextOrd = "(SELECT COALESCE(MAX(ord),0)+1 FROM items)"
  private var now: String { ISO8601DateFormatter().string(from: Date()) }

  init(path: String, scope: String) throws {
    var handle: OpaquePointer?
    guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          let handle else {
      sqlite3_close(handle)
      throw PaFailure.store
    }
    self.db = handle
    self.scope = scope
    sqlite3_busy_timeout(db, 2000)
    try checkScope()
  }

  deinit { sqlite3_close(db) }

  @discardableResult
  private func sql(_ query: String, _ args: [String] = []) throws -> [[String: String]] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else { throw PaFailure.store }
    defer { sqlite3_finalize(statement) }
    for (position, value) in args.enumerated() {
      let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
      guard sqlite3_bind_text(statement, Int32(position + 1), value, -1, copy) == SQLITE_OK else {
        throw PaFailure.store
      }
    }
    var rows = [[String: String]]()
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_DONE: return rows
      case SQLITE_ROW:
        var row = [String: String]()
        for index in 0..<sqlite3_column_count(statement) {
          if let text = sqlite3_column_text(statement, index) {
            row[String(cString: sqlite3_column_name(statement, index))] = String(cString: text)
          }
        }
        rows.append(row)
      default: throw PaFailure.store
      }
    }
  }

  private func checkScope() throws {
    guard try meta("edge.scope") == scope else { throw PaFailure.stale }
  }

  private func transaction<T>(_ work: () throws -> T) throws -> T {
    try sql("BEGIN IMMEDIATE")
    do {
      try checkScope()
      let result = try work()
      try sql("COMMIT")
      return result
    } catch {
      _ = try? sql("ROLLBACK")
      throw error
    }
  }

  func meta(_ key: String) throws -> String? {
    try sql("SELECT v FROM meta WHERE k=?", [key]).first?["v"]
  }

  private func put(_ key: String, _ value: String) throws {
    try sql("INSERT OR REPLACE INTO meta(k,v) VALUES(?,?)", [key, value])
  }

  func cursor() throws -> Int {
    try checkScope()
    return Int(try meta("lastSeq") ?? "") ?? 0
  }

  func resume(hostSeq: Int) throws -> [String] {
    try transaction {
      if hostSeq < (try cursor()) { try put("lastSeq", String(hostSeq)) }
      return try sql("SELECT client_id,json FROM outbox ORDER BY created,rowid").compactMap { row in
        guard let raw = row["json"], let id = row["client_id"] else { throw PaFailure.store }
        let frame = try PaMap.decode(Data(raw.utf8))
        if try invalidAction(frame) {
          try sql("DELETE FROM outbox WHERE client_id=?", [id])
          return nil
        }
        return raw
      }
    }
  }

  private func invalidAction(_ frame: PaMap, newChoice: Bool = false) throws -> Bool {
    guard frame["t"] as? String == "action" else { return false }
    let key = try frame.required("key")
    guard let row = try sql("SELECT type,state,dismissed,json,chosen FROM items WHERE id=?", [key]).first,
          row["state"] == nil, row["dismissed"] == "0", let raw = row["json"] else { return true }
    if newChoice && row["type"] == "approval" && row["chosen"] != nil { return true }
    let item = try PaMap.decode(Data(raw.utf8))
    if let expiry = paDate(item["expiresAt"] ?? item["callExpiresAt"]), expiry <= Date() { return true }
    let choice = try frame.required("buttonId")
    return !(item["buttons"] as? [PaMap] ?? []).contains { $0["id"] as? String == choice }
  }

  func enqueue(_ raw: String, local: [String: String]) throws {
    var frame = try PaMap.decode(Data(raw.utf8))
    let id = try frame.required("clientId")
    try transaction {
      switch frame["t"] as? String {
      case "message":
        if !local.isEmpty { frame["_local"] = local }
        try sql("INSERT OR IGNORE INTO items(id,ord,type,at,json) VALUES(?,\(nextOrd),'outgoing',?,?)",
                ["out:" + id, now, try frame.encoded()])
      case "action":
        if try invalidAction(frame, newChoice: true) { throw PaFailure.expired }
        try sql("UPDATE items SET chosen=? WHERE id=?", [try frame.required("buttonId"), try frame.required("key")])
      default: throw PaFailure.invalid
      }
      try sql("INSERT OR IGNORE INTO outbox(client_id,created,json) VALUES(?,?,?)",
              [id, String(Int64(Date().timeIntervalSince1970 * 1000)), raw])
    }
  }

  func accepted(_ clientID: String) throws {
    try transaction {
      try sql("DELETE FROM outbox WHERE client_id=?", [clientID])
      try sql("UPDATE items SET accepted=1 WHERE id=?", ["out:" + clientID])
    }
  }

  func dismiss(_ key: String) throws {
    _ = try transaction {
      try sql("UPDATE items SET dismissed=1,resolved_at=?,ord=\(nextOrd) WHERE id=? AND type='approval' AND state IS NULL AND dismissed=0", [now, key])
    }
  }

  func revoke() throws {
    try transaction { try put("native.revoked", scope) }
  }

  func callHandled(_ key: String, answer: Bool) throws {
    try transaction { try put("call.handled." + key, answer ? "answered" : "declined") }
  }

  /// Only return a cursor that is safe to ACK after COMMIT.
  func store(_ frame: PaMap, raw: String) throws -> (seq: Int, isNew: Bool) {
    let key = try frame.required("key")
    let type = try frame.required("t")
    guard let seq = frame["seq"] as? Int, seq > 0 else { throw PaFailure.invalid }
    return try transaction {
      let previous = try cursor()
      if seq <= previous { return (previous, false) }
      let fresh = try sql("SELECT id FROM items WHERE id=?", [key]).isEmpty
      if type == "approval-state" {
        let state = try frame.required("state")
        guard ["approved","rejected","handled-elsewhere","expired"].contains(state) else { throw PaFailure.invalid }
        if fresh {
          try sql("INSERT INTO items(id,ord,type,seq,at,json,state,resolved_at) VALUES(?,\(nextOrd),'approval',?,?,'{}',?,?)",
                  [key, String(seq), now, state, now])
        } else {
          try sql("""
            UPDATE items SET state=?,seq=?,resolved_at=COALESCE(resolved_at,?),
            ord=CASE WHEN state IS NULL THEN \(nextOrd) ELSE ord END WHERE id=?
            """, [state, String(seq), now, key])
        }
      } else {
        let at = frame["at"] as? String ?? now
        if fresh {
          try sql("INSERT INTO items(id,ord,type,seq,at,json) VALUES(?,\(nextOrd),?,?,?,?)",
                  [key, type, String(seq), at, raw])
        } else {
          try sql("UPDATE items SET seq=?,at=?,json=? WHERE id=?", [String(seq), at, raw, key])
        }
      }
      try put("lastSeq", String(seq))
      return (seq, fresh)
    }
  }
}
