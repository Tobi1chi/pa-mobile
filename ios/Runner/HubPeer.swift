import Darwin
import Foundation

/// Private local IPC. The shared Rust session owns the network state.
final class HubPeer {
  private let queue: DispatchQueue
  private let writer = DispatchQueue(label: "dev.paopen.iroh.writer")
  private let capacity = DispatchSemaphore(value: 128)
  private var socket: FileHandle?
  private var closed = false
  var event: ((UInt8, Data) throws -> Void)?
  var failure: (() -> Void)?
  init(queue: DispatchQueue) { self.queue = queue }

  func start(_ binding: PaBinding, relay: Bool) throws {
    var fds: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw PaFailure.offline }
    let file = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    _ = fcntl(fds[0], F_SETNOSIGPIPE, 1)
    socket = file
    pa_iroh_start(fds[1])
    var config = try PaMap.decode(JSONEncoder().encode(binding))
    config["useRelay"] = relay
    try put(1, JSONSerialization.data(withJSONObject: config))
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      do {
        while true {
          let header = try Self.read(file, 5)
          let n = header.dropFirst().reduce(0) { $0 << 8 | Int($1) }
          guard n <= (header[0] == 6 ? 2_097_152 : 12_582_912) else { throw PaFailure.invalid }
          let data = try Self.read(file, n)
          guard let self else { return }
          self.post { try $0.event?(header[0], data) }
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
  func send(_ envelope: PaMap, file: Bool = false) throws {
    try put(file ? 10 : 0, JSONSerialization.data(withJSONObject: envelope))
  }
  func close() {
    closed = true
    if let socket { _ = shutdown(socket.fileDescriptor, SHUT_RDWR) }
    socket = nil
  }
  deinit { close() }
}
