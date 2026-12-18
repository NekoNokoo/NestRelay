import XCTest

@testable import RelayCore

final class NetworkTests: XCTestCase {
  let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".cache/xray")
  var children = [Process]()
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  override func tearDown() {
    for p in children.reversed() where p.isRunning {
      p.terminate()
      p.waitUntilExit()
    }
    try? FileManager.default.removeItem(at: folder)
  }
  func run(_ file: String, _ args: [String], data: Data? = nil, output: Pipe? = nil) throws
    -> Process
  {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: file)
    p.currentDirectoryURL = folder
    p.arguments = args
    p.standardOutput = output ?? Pipe()
    p.standardError = FileHandle.nullDevice
    if data != nil { p.standardInput = pipe }
    try p.run()
    children.append(p)
    if let data {
      pipe.fileHandleForWriting.write(data)
      try pipe.fileHandleForWriting.close()
    }
    return p
  }
  func start(_ data: Data) throws -> Process {
    let p = try run(engine.path, ["run", "-c", "stdin:"], data: data)
    usleep(300000)
    XCTAssertTrue(p.isRunning)
    return p
  }
  func testTCP() throws { try transfer("tcp") }
  func testXHTTP() throws { try transfer("xhttp") }
  func transfer(_ transport: String) throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let base = Int.random(in: 25000...47000)
    let tls = String(base)
    let http = String(base + 1)
    let proxy = base + 4
    let key = try run(
      "/usr/bin/openssl",
      [
        "req", "-x509", "-nodes", "-newkey", "rsa:2048", "-keyout", "key", "-out", "cert", "-subj",
        "/CN=localhost", "-days", "1",
      ])
    key.waitUntilExit()
    XCTAssertEqual(key.terminationStatus, 0)
    let servers = try run(
      "/usr/bin/env",
      [
        "python3", "-c",
        """
        import ssl, http.server as h, threading
        class Handler(h.BaseHTTPRequestHandler):
         def do_GET(self):
          self.send_response(200)
          self.send_header("Content-Length", "8")
          self.end_headers()
          self.wfile.write(b'RELAY-OK')
        if not ssl.HAS_TLSv1_3: raise RuntimeError("Python 3 with TLS 1.3 required")
        ctx=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain('cert','key')
        ctx.set_alpn_protocols(['h2','http/1.1'])
        class Secure(h.ThreadingHTTPServer):
         def finish_request(self, request, addr):
          request.settimeout(3)
          with ctx.wrap_socket(request, server_side=True) as tls:
           if tls.selected_alpn_protocol() == 'h2':
            tls.sendall(bytes.fromhex("000000040000000000"))
           tls.recv(1024)
        s=Secure(('127.0.0.1',\(tls)), Handler)

        threading.Thread(target=s.serve_forever,daemon=True).start()
        h.ThreadingHTTPServer(('127.0.0.1',\(http)),Handler).serve_forever()
        """,
      ])
    func gateway(_ port: Int) throws -> Gateway {
      var g = try Gateway.create(engine: engine)
      g.listen = "127.0.0.1"
      g.port = port
      g.sni = "localhost"
      g.targetPort = base
      g.transport = transport
      g.clients = [Client(name: "test")]
      return g
    }
    var remote = try gateway(base + 2)
    remote.route = "direct"
    // Only the test exit may reach this loopback HTTP fixture.
    var fixture = try JSONSerialization.jsonObject(with: remote.config()) as! JSON
    var out = fixture["outbounds"] as! [JSON]
    out[1]["settings"] = [
      "finalRules": [
        ["action": "allow", "network": "tcp", "ip": ["127.0.0.1"], "port": http] as JSON
      ]
    ]
    fixture["outbounds"] = out
    let exitData = try JSONSerialization.data(withJSONObject: fixture)
    let vps = try start(exitData)
    var mac = try gateway(base + 3)
    let node = try Node.parse(remote.link(remote.clients[0]))
    mac.nodes = [node]
    mac.route = node.tag
    mac.clients[0].proxy = LocalProxy(port: base + 6)
    let relay = try start(mac.config())
    let outbound = try Node.parse(mac.link(mac.clients[0])).outbound()
    let inbound: JSON = ["listen": "127.0.0.1", "port": proxy, "protocol": "socks"]
    let config: JSON = ["inbounds": [inbound], "outbounds": [outbound]]
    _ = try start(JSONSerialization.data(withJSONObject: config))
    func get(_ via: Bool) throws -> Bool {
      let pipe = Pipe()
      let p = try run(
        "/usr/bin/curl",
        [
          "-q", "-fsS", "--max-time", "3", "--noproxy", "", "-x",
          via ? "socks5h://127.0.0.1:\(proxy)" : "", "http://127.0.0.1:\(http)/",
        ], output: pipe)
      p.waitUntilExit()
      return p.terminationStatus == 0
        && String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          == "RELAY-OK"
    }
    XCTAssertTrue(servers.isRunning)
    XCTAssertTrue(try get(false))
    XCTAssertTrue(try get(true))
    func local(_ type: String, _ password: String) throws -> Bool {
      let pipe = Pipe()
      let args = [
        "-q", "-fsS", "--max-time", "3", "--noproxy", "", "--config", "-", "-x",
        "\(type)://127.0.0.1:\(base+6)", "http://127.0.0.1:\(http)/",
      ]
      let p = try run(
        "/usr/bin/curl", args, data: Data("proxy-user = \"relay:\(password)\"\n".utf8), output: pipe
      )
      p.waitUntilExit()
      return p.terminationStatus == 0
        && String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          == "RELAY-OK"
    }
    let password = try XCTUnwrap(mac.clients[0].proxy?.password.uuidString)
    XCTAssertFalse(try local("socks5h", "invalid"))
    XCTAssertTrue(try local("socks5h", password))
    vps.terminate()
    vps.waitUntilExit()
    XCTAssertTrue(try get(false))
    XCTAssertFalse(try get(true))
    let restored = try start(exitData)
    XCTAssertTrue(try get(true))
    relay.terminate()
    relay.waitUntilExit()
    XCTAssertFalse(try get(true))
    guard transport == "tcp" else { return }
    // Real TCP probes and real Xray replacements. Advance only the scheduling clock.
    var backup = node
    backup.id = UUID()
    backup.port = base + 5
    var entries = fixture["inbounds"] as! [JSON]
    entries[0]["port"] = backup.port
    fixture["inbounds"] = entries
    _ = try start(JSONSerialization.data(withJSONObject: fixture))
    mac.clients[0].proxy?.kind = "http"
    mac.nodes.append(backup)
    mac.backups = [backup.tag]
    let store = ServiceStore(
      root: URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString))
    try store.prepare()
    defer { try? FileManager.default.removeItem(at: store.root) }
    let service = Supervisor(store: store, engine: engine)
    defer { service.shutdown() }
    XCTAssertTrue(service.replace(with: mac, persist: true))
    XCTAssertTrue(try get(true))
    XCTAssertFalse(try local("http", "invalid"))
    XCTAssertTrue(try local("http", password))
    let primary = restored
    primary.terminate()
    primary.waitUntilExit()
    var f = Failover()
    var now = Date()
    func switchTo(_ tag: String) throws {
      for _ in 1...45 {
        now.addTimeInterval(31)
        if let next = f.tick(mac, now: now, store: store) {
          XCTAssertEqual(next.route, tag)
          XCTAssertTrue(service.replace(with: next))
          XCTAssertTrue(try get(true))
          return
        }
        usleep(150000)
      }
      XCTFail("No transition")
    }
    try switchTo(backup.tag)
    _ = try start(exitData)
    try switchTo(node.tag)
    XCTAssertEqual(try store.load(), mac)
    var restricted = mac
    restricted.rules = [
      Rule(field: "port", value: http, action: "block", client: mac.clients[0].id)
    ]
    XCTAssertTrue(service.replace(with: restricted))
    XCTAssertFalse(try get(true))
    XCTAssertFalse(try local("http", password))
    restricted.rules = []
    // Test real domain matching without reaching public sites. The Host header
    // supplies the routing name. routeOnly keeps the destination on loopback.
    restricted.regional = RegionalPolicy(list: .extended)
    restricted.route = "block"
    restricted.backups = []
    var regional = try JSONSerialization.jsonObject(with: restricted.config()) as! JSON
    var exits = regional["outbounds"] as! [JSON]
    exits[1]["settings"] = out[1]["settings"]
    regional["outbounds"] = exits
    service.shutdown()
    let bypass = try start(JSONSerialization.data(withJSONObject: regional))
    func byHost(_ host: String) throws -> Bool {
      let pipe = Pipe()
      let p = try run(
        "/usr/bin/curl",
        [
          "-q", "-fsS", "--max-time", "3", "--noproxy", "", "-x", "socks5h://127.0.0.1:\(proxy)",
          "-H", "Host: " + host, "http://127.0.0.1:\(http)/",
        ], output: pipe)
      p.waitUntilExit()
      return p.terminationStatus == 0
        && String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
          == "RELAY-OK"
    }
    XCTAssertTrue(try byHost("login.gosuslugi.ru"))
    XCTAssertFalse(try byHost("notgosuslugi.ru"))
    XCTAssertFalse(try byHost("example.org"))
    bypass.terminate()
    bypass.waitUntilExit()
    restricted.regional = nil
    restricted.route = node.tag
    restricted.clients[0].enabled = false
    XCTAssertTrue(service.replace(with: restricted))
    XCTAssertFalse(try get(true))
  }
}
