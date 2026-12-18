import Darwin
import Foundation

private struct ServiceError: LocalizedError {
  var errorDescription: String?
  init(_ ru: String, _ en: String) { errorDescription = tr(ru, en) }
}

struct ServiceState: Codable {
  var health: AutoPicker?
  var accepted: UUID?
  var rejected: UUID?
  var pid: pid_t?
  var route: String?
  var timestamp = Date()
  var status = "Stopped"

  var running: Bool {
    guard let pid, pid > 0, status == "Running", Date().timeIntervalSince(timestamp) < 15 else {
      return false
    }
    return kill(pid, 0) == 0
  }
}

private struct Request: Codable {
  let id: UUID
  let deadline: Date
  let gateway: Gateway
}

struct ServiceStore {
  let root: URL
  private let fm = FileManager.default
  var active: URL { root.appendingPathComponent("gateway.json") }
  var saved: URL { root.appendingPathComponent("stopped.json") }
  var pending: URL { root.appendingPathComponent("request.json") }
  var heartbeat: URL { root.appendingPathComponent("state.json") }
  private var events: URL { root.appendingPathComponent("events.log") }

  func prepare() throws {
    try fm.createDirectory(
      at: root, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), fchmod(fd, 0o700) == 0 else {
      throw POSIXError(.EACCES)
    }
  }

  static func write(_ data: Data, to url: URL) throws {
    let tmp = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
    let fd = open(tmp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { unlink(tmp.path) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data)
    try file.close()
    guard rename(tmp.path, url.path) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  func withLock<T>(_ block: () throws -> T) throws -> T {
    let fd = open(
      root.appendingPathComponent("control.lock").path,
      O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw POSIXError(.EACCES) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw ServiceError("Служба уже настраивается", "Another change is in progress")
    }
    return try block()
  }

  func load() throws -> Gateway? {
    let url = fm.fileExists(atPath: active.path) ? active : saved
    guard fm.fileExists(atPath: url.path) else { return nil }
    return try JSONDecoder().decode(Gateway.self, from: Data(contentsOf: url))
  }

  func submit(_ gateway: Gateway) throws -> UUID {
    let request = Request(id: UUID(), deadline: Date().addingTimeInterval(12), gateway: gateway)
    try Self.write(JSONEncoder().encode(request), to: pending)
    return request.id
  }

  var state: ServiceState? {
    try? JSONDecoder().decode(ServiceState.self, from: Data(contentsOf: heartbeat))
  }

  func logs() -> [String] {
    (try? String(contentsOf: events, encoding: .utf8).split(separator: "\n").map(String.init)) ?? []
  }

  func log(_ event: String) {
    var lines = Array(logs().suffix(199))
    lines.append(ISO8601DateFormatter().string(from: Date()) + " " + event)
    try? Self.write(Data(lines.joined(separator: "\n").utf8), to: events)
  }
}

enum Control {
  #if RELAY_PREVIEW
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
  #else
    static let root = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/Relay")
  #endif
  static let store = ServiceStore(root: root)
  private static let binaries = Bundle.main.executableURL!.deletingLastPathComponent()
  static let engine = binaries.appendingPathComponent("xray")
  private static let label = "local.relay.service"
  private static let domain = "gui/\(getuid())"
  private static let job = domain + "/" + label
  private static let plist = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/LaunchAgents/\(label).plist")

  static var isRunning: Bool { store.state?.running == true }
  static func logs() -> [String] { store.logs() }
  static func load() throws -> Gateway? { try store.load() }

  static func status() -> String {
    guard let state = store.state else { return "Stopped" }
    if state.running { return "Running" }
    if state.status == "Stopped" { return "Stopped" }
    return Date().timeIntervalSince(state.timestamp) < 15 ? "Restarting" : "Offline"
  }

  private static func launchctl(_ args: String...) throws -> Bool {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    task.arguments = args
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try task.run()
    task.waitUntilExit()
    return task.terminationStatus == 0
  }

  private static func register() throws {
    let service = binaries.appendingPathComponent("RelayService")
    guard FileManager.default.isExecutableFile(atPath: service.path) else {
      throw ServiceError("Не найден RelayService", "RelayService is missing")
    }
    let values: [String: Any] = [
      "Label": label, "ProgramArguments": [service.path], "RunAtLoad": true,
      "KeepAlive": true, "ThrottleInterval": 5, "ExitTimeOut": 8, "Umask": 0o077,
    ]
    let data = try PropertyListSerialization.data(
      fromPropertyList: values, format: .xml, options: 0)
    let unchanged = (try? Data(contentsOf: plist)) == data
    if try launchctl("print", job) {
      if unchanged { return }
      try unload()
    }
    try FileManager.default.createDirectory(
      at: plist.deletingLastPathComponent(),
      withIntermediateDirectories: true)
    try ServiceStore.write(data, to: plist)
    guard try launchctl("bootstrap", domain, plist.path) else {
      throw ServiceError(
        "Проверьте разрешение фоновой работы Nest Relay в macOS",
        "Check Nest Relay background permissions in macOS")
    }
  }

  private static func unload() throws {
    if try launchctl("print", job) {
      guard try launchctl("bootout", job) else {
        throw ServiceError("Не удалось остановить службу", "Cannot stop service")
      }
      for _ in 0..<80 {
        if try !launchctl("print", job) { return }
        usleep(100_000)
      }
      throw ServiceError("Служба ещё работает", "Service is still running")
    }
  }

  static func apply(_ gateway: Gateway, expected: Gateway?) throws {
    try store.prepare()
    try store.withLock {
      guard try store.load() == expected else {
        throw ServiceError("Маршрут изменён. Проверьте черновик.", "Route changed. Review your draft.")
      }
      let existed = FileManager.default.fileExists(atPath: plist.path)
      do {
        try register()
        let id = try store.submit(gateway)
        defer { unlink(store.pending.path) }
        for _ in 0..<180 {
          if let state = store.state {
            if state.accepted == id { return }
            if state.rejected == id {
              throw ServiceError(
                "Xray отклонил настройки. Проверьте адрес и порт.",
                "Xray rejected the configuration. Check the address and port.")
            }
          }
          usleep(100_000)
        }
        throw ServiceError("Служба не ответила", "Service timed out")
      } catch {
        if !existed {
          try? unload()
          unlink(plist.path)
        }
        throw error
      }
    }
  }

  static func stop() throws {
    try store.prepare()
    try store.withLock {
      try unload()
      for url in [plist, store.pending, store.heartbeat]
      where FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
      if FileManager.default.fileExists(atPath: store.active.path),
        rename(store.active.path, store.saved.path) != 0
      {
        throw POSIXError(.EIO)
      }
    }
  }
}

// Inherit the launchd process group so an abrupt supervisor exit also tears down Xray.
private final class EngineChild {
  private(set) var pid: pid_t = 0
  private var status: Int32 = 0

  init(engine: URL, configuration: URL, test: Bool) throws {
    let args = [engine.path, "run"] + (test ? ["-test"] : []) + ["-c", configuration.path]
    var argv = args.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var actions: posix_spawn_file_actions_t?
    guard posix_spawn_file_actions_init(&actions) == 0 else { throw POSIXError(.EIO) }
    defer { posix_spawn_file_actions_destroy(&actions) }
    for fd in 0...2 {
      guard posix_spawn_file_actions_addopen(&actions, Int32(fd), "/dev/null", O_RDWR, 0) == 0
      else {
        throw POSIXError(.EIO)
      }
    }
    let result = posix_spawn(&pid, engine.path, &actions, nil, &argv, environ)
    guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
  }

  var alive: Bool {
    guard pid > 0 else { return false }
    var result: pid_t
    repeat { result = waitpid(pid, &status, WNOHANG) } while result < 0 && errno == EINTR
    if result == 0 { return true }
    pid = 0
    return false
  }

  func wait(seconds: Double) -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while alive && ProcessInfo.processInfo.systemUptime < end { usleep(30_000) }
    return !alive && status == 0
  }

  func stop() {
    guard alive else { return }
    kill(pid, SIGTERM)
    _ = wait(seconds: 1)
    if alive {
      kill(pid, SIGKILL)
      while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
      pid = 0
    }
  }

  deinit { stop() }
}

final class Supervisor {
  let store: ServiceStore
  let engine: URL
  var health: AutoPicker? {
    get { state.health }
    set { state.health = newValue }
  }
  private var state = ServiceState()
  private var child: EngineChild?
  private(set) var bridges: [UUID: AWGBridge] = [:]
  private var applied: Gateway?
  private(set) var gateway: Gateway?
  private var retry = Date.distantPast
  private var nextHeartbeat = Date.distantPast
  var onStart: () -> Void = {}
  var beforeStop: () -> Void = {}

  init(store: ServiceStore, engine: URL) {
    self.store = store
    self.engine = engine
    if FileManager.default.fileExists(atPath: store.active.path) {
      gateway = try? store.load()
      applied = gateway
    }
  }

  private var config: URL { store.root.appendingPathComponent("runtime.json") }

  private func validate(_ gateway: Gateway, probe: ExitCheck.Proxy? = nil) throws -> [UUID: AWGBridge] {
    let used = Set([gateway.route] + gateway.clients.map(\.route) + gateway.rules.map(\.action))
    var pending: [UUID: AWGBridge] = [:]
    for node in gateway.nodes where used.contains(node.tag) {
      guard let profile = node.amnezia else { continue }
      try node.validate()
      pending[node.id] = try AWGBridge(profile: profile, engine: engine)
    }
    try ServiceStore.write(gateway.config(root: store.root, bridges: pending, probe: probe), to: config)
    let test = try EngineChild(engine: engine, configuration: config, test: true)
    guard test.wait(seconds: 4) else { throw POSIXError(.EINVAL) }
    return pending
  }

  private func start(with pending: [UUID: AWGBridge]) throws {
    // SIGKILL leaves the old Unix socket behind. Only start after reaping the child.
    let socket = store.root.appendingPathComponent("stats.sock")
    unlink(socket.path)
    let process = try EngineChild(engine: engine, configuration: config, test: false)
    _ = process.wait(seconds: 0.6)
    guard process.alive, pending.values.allSatisfy(\.alive),
      FileManager.default.fileExists(atPath: socket.path)
    else {
      throw POSIXError(.EADDRINUSE)
    }
    child = process
    bridges = pending
    onStart()
  }

  private func stopEngine() {
    if child?.alive == true { beforeStop() }
    child?.stop()
    child = nil
    bridges.removeAll()
  }

  private func publish() {
    state.pid = child?.pid
    state.route = applied?.route
    state.timestamp = Date()
    state.status = child != nil ? "Running" : (applied == nil ? "Stopped" : "Restarting")
    try? ServiceStore.write(JSONEncoder().encode(state), to: store.heartbeat)
    nextHeartbeat = Date().addingTimeInterval(3)
  }

  // Keep the old engine until candidate validation succeeds. Commit only after binding.
  @discardableResult
  func replace(with candidate: Gateway, persist: Bool = false, probe: ExitCheck.Proxy? = nil) -> Bool {
    defer { unlink(config.path) }
    do {
      guard !persist || candidate.automatic == nil || candidate.route == "block" else {
        throw POSIXError(.EINVAL)
      }
      let pending = try validate(candidate, probe: probe)
      stopEngine()
      try start(with: pending)
      if persist {
        do {
          try ServiceStore.write(JSONEncoder().encode(candidate), to: store.active)
        } catch {
          stopEngine()
          throw error
        }
        unlink(store.saved.path)
        health = nil
        gateway = candidate
      }
      applied = candidate
      store.log(persist ? "Configuration accepted" : "Route changed")
      publish()
      return true
    } catch {
      store.log("Configuration rejected")
      // The saved auto policy starts blocked. If even that policy cannot
      // be installed, stop serving until we can restart with it safely.
      if !persist, candidate.automatic != nil, candidate.route == "block", candidate == gateway {
        stopEngine()
        applied = candidate
        retry = Date().addingTimeInterval(5)
        publish()
        return false
      }
      retry = .distantPast
      restartIfNeeded()
      return false
    }
  }

  func mobileSwitch(_ next: Gateway, deadline: Date, authorized: () -> Bool,
    probe: ((Node) throws -> Void)? = nil) throws -> Int? {
    guard let old = applied else { throw POSIXError(.ENOENT) }
    let manual = next.nodes.first { $0.tag == next.route }
    guard manual != nil || (next.automatic != nil && next.route == "block") else {
      throw POSIXError(.EINVAL)
    }
    if let manual {
      guard authorized(), deadline > Date() else { throw POSIXError(.ETIMEDOUT) }
      if let probe { try probe(manual) }
      else { _ = try ExitCheck.probe(manual, engine: engine, existing: bridges[manual.id]) }
    }
    let proxy = try manual.map { _ in ExitCheck.Proxy(port: try ExitCheck.temporaryPort()) }
    guard authorized(), Date() < deadline, replace(with: next, probe: proxy) else {
      throw POSIXError(.EIO)
    }
    do {
      var latency: Int?
      if let proxy, let manual {
        guard let pid = child?.pid, ExitCheck.listening(pid: pid, port: proxy.port) else {
          throw POSIXError(.ECONNREFUSED)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        if let probe { try probe(manual) }
        else { _ = try ExitCheck.request(proxy, seconds: deadline.timeIntervalSinceNow) }
        latency = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
      }
      guard authorized(), Date() < deadline, child?.alive == true else { throw POSIXError(.ETIMEDOUT) }
      try ServiceStore.write(JSONEncoder().encode(next), to: store.active)
      gateway = next
      health = nil
      state.accepted = UUID()
      publish()
      return latency
    } catch {
      if !replace(with: old) {
        stopEngine()
        applied = old
        retry = Date().addingTimeInterval(5)
        publish()
      }
      throw error
    }
  }

  private func restartIfNeeded() {
    if let child, !child.alive || !bridges.values.allSatisfy(\.alive) {
      store.log("Engine or tunnel exited")
      stopEngine()
    }
    guard child == nil, let applied, Date() >= retry else { return }
    defer { unlink(config.path) }
    do {
      try start(with: validate(applied))
      store.log("Engine started")
    } catch {
      retry = Date().addingTimeInterval(5)
      store.log("Engine unavailable. Retrying")
    }
    publish()
  }

  func step() {
    if FileManager.default.fileExists(atPath: store.pending.path) {
      if let request = try? JSONDecoder().decode(
        Request.self, from: Data(contentsOf: store.pending))
      {
        let accepted = request.deadline > Date() && replace(with: request.gateway, persist: true)
        // Remove this request before acknowledging it. The next user operation may start immediately.
        unlink(store.pending.path)
        if accepted { state.accepted = request.id } else { state.rejected = request.id }
        publish()
      } else {
        unlink(store.pending.path)
      }
    }
    restartIfNeeded()
    if Date() >= nextHeartbeat { publish() }
  }

  func shutdown() {
    stopEngine()
    applied = nil
    publish()
    store.log("Service stopped")
  }
}
