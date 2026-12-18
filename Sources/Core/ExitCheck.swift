import Darwin
import Foundation

enum ExitCheck {
  private static var failure: RelayError {
    RelayError(
      tr(
        "Не удалось проверить IP через клиента. Проверьте службу, маршрут и доступ к ipify.",
        "Client IP check failed. Check the service, route and access to ipify."))
  }

  static func profile(gateway: Gateway, client: Client) throws -> Node {
    guard client.enabled,
      gateway.clients.contains(where: { $0.id == client.id && $0.user == client.user && $0.enabled }
      )
    else { throw RelayError(tr("Выберите активного клиента.", "Select an enabled client.")) }
    var node = gateway.profile(client)
    node.host = gateway.listen == "::" ? "::1" : "127.0.0.1"
    try node.validate()
    return node
  }

  static func address(gateway: Gateway, client: Client, engine: URL) throws -> String {
    let node = try profile(gateway: gateway, client: client)
    return try probe(node, engine: engine, deployment: false)
  }

  static func probe(_ node: Node, engine: URL, deployment: Bool = true, existing: AWGBridge? = nil)
    throws -> String
  {
    try withProxy(profile: node, engine: engine, deployment: deployment, existing: existing) {
      try request($0)
    }
  }

  static func request(_ proxy: Proxy, seconds: Double = 11) throws -> String {
    guard seconds > 0 else { throw failure }
    let output = Pipe()
    // No curlrc, environment proxies, redirects or local resolution of the destination.
    let args = [
      "-q", "--silent", "--fail", "--proto", "=https", "--noproxy", "",
      "--connect-timeout", "6", "--max-time", "10", "--max-filesize", "64",
      "--proxy", "socks5h://127.0.0.1:\(proxy.port)", "--config", "-",
      "https://api64.ipify.org/",
    ]
    let input = Data("proxy-user = \"\(proxy.user):\(proxy.password)\"\n".utf8)
    let curl = try start(URL(fileURLWithPath: "/usr/bin/curl"), args, input, output: output)
    defer { stop(curl) }
    let deadline = DispatchTime.now() + min(11, seconds)
    while curl.isRunning && DispatchTime.now() < deadline { usleep(25_000) }
    guard !curl.isRunning, curl.terminationStatus == 0,
      let data = try output.fileHandleForReading.read(upToCount: 65), data.count <= 64,
      let address = Diagnostics.parseAddress(String(decoding: data, as: UTF8.self))
    else { throw failure }
    return address
  }

  struct Proxy {
    let port: Int
    let user = UUID().uuidString
    let password = UUID().uuidString
  }

  static func withProxy<T>(
    profile: Node, engine: URL, deployment: Bool = false, existing: AWGBridge? = nil,
    body: (Proxy) throws -> T
  ) throws -> T {
    guard deployment || ["127.0.0.1", "::1"].contains(profile.host) else { throw failure }
    let proxy = Proxy(port: try temporaryPort())
    guard proxy.port != profile.port else { throw failure }
    let account = ["user": proxy.user, "pass": proxy.password]
    let inbound: JSON = [
      "listen": "127.0.0.1", "port": proxy.port, "protocol": "socks",
      "settings": ["auth": "password", "accounts": [account], "udp": false] as JSON,
    ]
    let bridge = try existing ?? profile.amnezia.map { try AWGBridge(profile: $0, engine: engine) }
    defer { withExtendedLifetime(bridge) {} }
    let config: JSON = [
      "inbounds": [inbound], "outbounds": [try profile.outbound(bridge: bridge)],
      "log": ["loglevel": "none"],
    ]
    let data = try JSONSerialization.data(withJSONObject: config)
    let xray = try start(engine, ["run", "-c", "stdin:"], data)
    defer { stop(xray) }
    let deadline = DispatchTime.now() + 3
    while xray.isRunning && DispatchTime.now() < deadline {
      usleep(30_000)
      if listening(pid: xray.processIdentifier, port: proxy.port) {
        guard xray.isRunning else { throw failure }
        let result = try body(proxy)
        guard xray.isRunning else { throw failure }
        return result
      }
    }
    throw failure
  }

  // Another process could take the ephemeral port before Xray binds. Verify ownership
  // before passing credentials to curl, and fail closed if the OS cannot confirm it.
  static func listening(pid: pid_t, port: Int) -> Bool {
    guard pid > 0 else { return false }
    var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
    let bytes = fds.withUnsafeMutableBytes {
      proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
    }
    guard bytes > 0 else { return false }
    let size = Int32(MemoryLayout<socket_fdinfo>.size)
    for fd in fds.prefix(Int(bytes) / MemoryLayout<proc_fdinfo>.stride)
    where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
      var info = socket_fdinfo()
      guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size,
        info.psi.soi_kind == SOCKINFO_TCP
      else { continue }
      let tcp = info.psi.soi_proto.pri_tcp
      if tcp.tcpsi_state == TSI_S_LISTEN
        && Int(UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport).bigEndian) == port
      {
        return true
      }
    }
    return false
  }

  static func temporaryPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw failure }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(address.sin_len)
    try withUnsafeMutablePointer(to: &address) { ptr in
      try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        guard bind(fd, $0, size) == 0, getsockname(fd, $0, &size) == 0 else { throw failure }
      }
    }
    return Int(UInt16(bigEndian: address.sin_port))
  }

  // Pre-fill a bounded pipe. No plaintext file, secret argument, inherited proxy or debug log.
  private static func start(
    _ executable: URL, _ arguments: [String], _ input: Data, output: Pipe? = nil
  ) throws -> Process {
    guard input.count <= 8192 else { throw failure }
    let process = Process()
    let pipe = Pipe()
    try pipe.fileHandleForWriting.write(contentsOf: input)
    try pipe.fileHandleForWriting.close()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = [:]
    process.standardInput = pipe.fileHandleForReading
    process.standardOutput = output ?? FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
  }

  private static func stop(_ process: Process) {
    guard process.isRunning else { return }
    process.terminate()
    let deadline = DispatchTime.now() + .milliseconds(500)
    while process.isRunning && DispatchTime.now() < deadline { usleep(10_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
  }
}
