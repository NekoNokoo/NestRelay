import Darwin
import Foundation

/// One userspace tunnel per active AmneziaWG node. The child exits on stdin EOF.
final class AWGBridge {
  private let process = Process()
  private let input = Pipe()
  private let password = UUID().uuidString
  private var port = 0

  var alive: Bool { process.isRunning }
  var pid: pid_t { process.processIdentifier }

  init(profile: String, engine: URL) throws {
    var request = try JSONEncoder().encode(["Profile": profile, "Password": password])
    request.append(10)
    let output = Pipe()
    let reader = output.fileHandleForReading.fileDescriptor
    let writer = input.fileHandleForWriting.fileDescriptor
    // The lease must never be inherited by Xray, including its validation runs.
    guard request.count <= 8192, fcntl(writer, F_SETFD, FD_CLOEXEC) == 0,
      fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
      fcntl(reader, F_SETFL, O_NONBLOCK) == 0
    else { throw RelayError("RelayAWG") }
    process.executableURL = engine.deletingLastPathComponent().appendingPathComponent("RelayAWG")
    process.environment = [:]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()

    guard request.withUnsafeBytes({ write(writer, $0.baseAddress, $0.count) }) == request.count
    else { throw RelayError("RelayAWG") }
    var line = [UInt8]()
    var byte: UInt8 = 0
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while alive && ProcessInfo.processInfo.systemUptime < deadline {
      let count = read(reader, &byte, 1)
      if count < 0 && (errno == EAGAIN || errno == EINTR) {
        usleep(10_000)
        continue
      }
      guard count == 1 else { break }
      if byte == 10, let value = Int(String(decoding: line, as: UTF8.self)),
        (1...65535).contains(value)
      {
        port = value
        return
      }
      guard line.count < 5, (48...57).contains(byte) else { break }
      line.append(byte)
    }
    throw RelayError(tr("Не удалось запустить RelayAWG.", "RelayAWG failed to start."))
  }

  func outbound(tag: String) -> JSON {
    let user = ["user": "relay", "pass": password]
    let server: JSON = ["address": "127.0.0.1", "port": port, "users": [user]]
    return ["protocol": "socks", "tag": tag, "settings": ["servers": [server]]]
  }

  deinit {
    try? input.fileHandleForWriting.close()
    guard alive else { return }
    let deadline = ProcessInfo.processInfo.systemUptime + 0.5
    while alive && ProcessInfo.processInfo.systemUptime < deadline { usleep(10_000) }
    if alive { kill(pid, SIGKILL) }
    process.waitUntilExit()
  }
}
