import CryptoKit
import Darwin
import Foundation

private func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
func hashText(_ text: String) -> String { digest(Data(text.utf8)) }

extension Gateway {
  func mobileVersion() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return digest(try encoder.encode(self))
  }

  func mobileChange(_ mode: String, version: String) throws -> Gateway {
    guard try mobileVersion() == version, !nodes.isEmpty else { throw POSIXError(.ESTALE) }
    var next = self
    if mode == "*" {
      next.enableAuto("*")
    } else if let node = nodes.first(where: { "auto-" + $0.tag == mode }) {
      next.enableAuto(node.host)
    } else if nodes.contains(where: { $0.tag == mode }) {
      next.connect(mode, client: nil)
    } else {
      throw POSIXError(.EINVAL)
    }
    return next
  }
}

struct MobileDevice: Codable {
  let id: String
  var created = Date()
  var alive: Bool { Date().timeIntervalSince(created) < 30 * 86400 }
}

struct MobileAccess: Codable {
  var devices = [MobileDevice]()
  var until = Date.distantPast
  private var secret: String?
  private var browserHash: String?
  private var request: String?
  private var approved = false
  var pending: String? { Date() < until && !approved ? request : nil }

  mutating func invite() -> String {
    let code = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    secret = hashText(code)
    browserHash = nil
    request = nil
    approved = false
    until = Date().addingTimeInterval(120)
    return code
  }

  mutating func approve(_ id: String) throws {
    guard pending == id else { throw POSIXError(.EPERM) }
    approved = true
  }

  mutating func pair(_ code: String, browser: UUID) throws -> String? {
    guard until > Date(), hashText(code.lowercased()) == secret else { throw POSIXError(.EPERM) }
    let key = hashText(browser.uuidString)
    if request == nil {
      browserHash = key
      request = UUID().uuidString
    }
    guard browserHash == key else { throw POSIXError(.EPERM) }
    guard approved else { return nil }
    let token = UUID().uuidString + UUID().uuidString
    devices.removeAll { !$0.alive }
    devices.append(MobileDevice(id: hashText(token)))
    secret = nil
    browserHash = nil
    request = nil
    approved = false
    return token
  }
  func valid(_ token: String) -> Bool {
    let id = hashText(token)
    return devices.contains { $0.id == id && $0.alive }
  }
}

struct MobileSnapshot {
  var config: MobileConfig?
  var status = "off"
  var pending: String?
  var devices = [MobileDevice]()
}

struct MobileJob: Codable {
  let id: UUID
  let version: String
  let mode: String
  var owner: String?
  var deadline: Date?
  var target: String?
}

struct MobileRecord: Codable {
  var config: MobileConfig?
  var access = MobileAccess()
  var job: MobileJob?
  var history = [UUID]()
  var result: String?
  var checked: Date?
  var latency: Int?
  var route: String?
  var generation = UUID()
}

struct MobileAdmin {
  let store: ServiceStore
  private var file: URL { store.root.appendingPathComponent("mobile.json") }
  var heartbeat: URL { store.root.appendingPathComponent("mobile.status") }
  var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

  func read() throws -> MobileRecord {
    guard exists else { return MobileRecord() }
    return try JSONDecoder().decode(MobileRecord.self, from: Data(contentsOf: file))
  }

  // Separate from control.lock: network requests never wait for an engine restart.
  func update<T>(_ body: (inout MobileRecord) throws -> T) throws -> T {
    try store.prepare()
    let fd = open(
      store.root.appendingPathComponent("mobile.lock").path,
      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(.EBUSY) }
    var record = try read()
    let value = try body(&record)
    try ServiceStore.write(JSONEncoder().encode(record), to: file)
    return value
  }

  func snapshot() -> MobileSnapshot {
    guard let record = try? read(), let config = record.config else { return MobileSnapshot() }
    let line = (try? String(contentsOf: heartbeat, encoding: .utf8)) ?? ""
    let parts = line.split(separator: " ")
    var status = "off"
    if parts.count == 3, parts[0] == record.generation.uuidString,
      let time = Double(parts[1]), Date().timeIntervalSince1970 - time < 12
    {
      status = String(parts[2])
    }
    return MobileSnapshot(
      config: config, status: status, pending: record.access.pending,
      devices: record.access.devices.filter { $0.alive })
  }

  func configure(_ config: MobileConfig?) throws {
    try config?.validate()
    try update { $0 = MobileRecord(config: config) }
  }
  func invite() throws -> String {
    try update {
      guard $0.config != nil else { throw POSIXError(.EINVAL) }
      return $0.access.invite()
    }
  }
  func approve(_ id: String) throws { try update { try $0.access.approve(id) } }
  func revoke(_ id: String) throws { try update { $0.access.devices.removeAll { $0.id == id } } }
}
