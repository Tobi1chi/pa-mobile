import Darwin
import Foundation

/// The shared Rust endpoint owns QUIC. Noise stays on PaTransport's serial queue.
final class HubPeer {
  let id = "hub-" + UUID().uuidString
  private let queue: DispatchQueue
  private let writer = DispatchQueue(label: "dev.paopen.iroh.writer")
  private let capacity = DispatchSemaphore(value: 128)
  private let noise: PaNoise
  private let device: String
  private var socket: FileHandle?
  private var established = false
  private var closed = false
  private(set) var path = "offline"
  var signal: ((PaMap) throws -> Void)?
  var failure: (() -> Void)?
  var incoming: ((Data) throws -> Void)?
  var ready: (() throws -> Void)?
  var media: ((UInt8, Data) -> Void)?
  private var subscribed = false
  var routeChanged: (() -> Void)?

  init(_ pair: PaBinding, queue: DispatchQueue) throws {
    device = pair.device.id
    noise = try pair.noise()
    self.queue = queue
  }

  func start() throws {
    var fds: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw PaFailure.offline }
    let file = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    _ = fcntl(fds[0], F_SETNOSIGPIPE, 1)
    socket = file
    pa_iroh_start(fds[1])
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      do {
        while true {
          let header = try Self.read(file, 5)
          let n = header.dropFirst().reduce(0) { $0 << 8 | Int($1) }
          guard n <= (header[0] == 6 ? 2_097_152 : 32768) else { throw PaFailure.invalid }
          let data = try Self.read(file, n)
          guard let self else { return }
          self.post { try $0.packet(header[0], data) }
        }
      } catch { self?.post { $0.failure?() } }
    }
  }

  private static func read(_ file: FileHandle, _ n: Int) throws -> Data {
    var buffer = Data()
    while buffer.count < n {
      guard let part = try file.read(upToCount: n - buffer.count), !part.isEmpty else {
        throw PaFailure.offline
      }
      buffer.append(part)
    }
    return buffer
  }

  private func post(_ f: @escaping (HubPeer) throws -> Void) {
    queue.async { [weak self] in
      guard let self, !self.closed else { return }
      do { try f(self) } catch { self.failure?() }
    }
  }

  private func packet(_ tag: UInt8, _ bytes: Data) throws {
    switch tag {
    case 1:
      try signal?(["t": "hub.iroh", "id": id, "data": String(decoding: bytes, as: UTF8.self)])
    case 2, 3:
      let first = path == "offline"
      path = tag == 2 ? "iroh-direct" : "iroh-relay"
      if first { try put(0, noise.initiate(deviceID: device)) } else { routeChanged?() }
    case 6, 8:
      if tag == 6 && bytes.isEmpty { subscribed = false }
      if established { media?(tag, bytes) }
    case 0:
      if established {
        try incoming?(noise.decrypt(bytes))
      } else {
        try noise.finish(bytes)
        established = true
        try ready?()
      }
    default: throw PaFailure.invalid
    }
  }

  private func put(_ tag: UInt8, _ data: Data) throws {
    guard let socket, capacity.wait(timeout: .now()) == .success else { throw PaFailure.offline }
    var frame = Data([tag])
    withUnsafeBytes(of: UInt32(data.count).bigEndian) { frame.append(contentsOf: $0) }
    frame.append(data)
    writer.async { [weak self, capacity, frame] in
      defer { capacity.signal() }
      do { try socket.write(contentsOf: frame) } catch { self?.post { $0.failure?() } }
    }
  }

  func capture(_ pcm: Data) { try? put(8, pcm) }
  func subscribe() throws {
    if !subscribed {
      try put(6, Data())
      subscribed = true
    }
  }
  func send(_ clear: Data) throws { try put(0, noise.encrypt(clear)) }
  func receive(_ env: PaMap) throws {
    if env["t"] as? String == "hub.iroh.addr" {
      try put(1, Data(env.required("data").utf8))
    } else if !established {
      failure?()
    }
  }
  func close() {
    closed = true
    if let socket { _ = shutdown(socket.fileDescriptor, SHUT_RDWR) }
    socket = nil
  }
  deinit { close() }
}
