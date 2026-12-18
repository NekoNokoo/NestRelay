import XCTest

@testable import RelayCore

final class HysteriaTests: XCTestCase {
  let pin = String(repeating: "ab", count: 32)

  func testPinnedIPv6ImportAndExport() throws {
    let link = "hy2://p%40ss%3A%2B@[::1]/?pinSHA256=\(pin)&sni=relay.invalid#Test"
    let node = try XCTUnwrap(NodeImport.parse(link).first)
    XCTAssertEqual(node.host, "::1")
    XCTAssertEqual(node.port, 443)
    XCTAssertEqual(node.sni, "relay.invalid")
    XCTAssertEqual(node.name, "Test")
    let exported = try Node.parse(node.link())
    XCTAssertEqual(exported.host, "::1")
    let outbound = try exported.outbound()
    XCTAssertEqual(outbound["protocol"] as? String, "hysteria")
    let stream = try XCTUnwrap(outbound["streamSettings"] as? JSON)
    let tls = try XCTUnwrap(stream["tlsSettings"] as? JSON)
    XCTAssertEqual(tls["pinnedPeerCertSha256"] as? String, pin)
    XCTAssertNil(tls["allowInsecure"])
    XCTAssertEqual((stream["hysteriaSettings"] as? JSON)?["auth"] as? String, "p@ss:+")
  }

  func testRejectUnpinnedOrAmbiguousParameters() {
    let prefix = "hysteria2://secret@localhost:443/?"
    for query in [
      "", "pinSHA256=abc", "pinSHA256=\(pin)&pinSHA256=\(pin)",
      "pinSHA256=\(pin)&insecure=1", "pinSHA256=\(pin)&obfs=salamander",
      "pinSHA256=\(pin)&sni=bad%20host",
    ] {
      XCTAssertThrowsError(try Node.parse(prefix + query))
    }
    XCTAssertThrowsError(try Node.parse("hy2://@localhost:8443/?pinSHA256=\(pin)"))
    XCTAssertThrowsError(try Node.parse("hy2://secret@localhost:70000/?pinSHA256=\(pin)"))
    XCTAssertThrowsError(
      try Node.parse("hy2://secret@localhost:9999999999999999999999/?pinSHA256=\(pin)"))
    XCTAssertThrowsError(try Node.parse("hy2://secret@localhost:443/?pinSHA256=\(pin),\(pin)"))
  }

  func testRejectEmptyServerPasswordAndInvalidPort() {
    XCTAssertThrowsError(try Hysteria.server(port: 443, password: "", cert: "cert", key: "key"))
    XCTAssertThrowsError(
      try Hysteria.server(port: 0, password: UUID().uuidString, cert: "cert", key: "key"))
  }
}

extension NetworkTests {
  func testHysteriaAuthenticatedUploadAndPinMismatch() throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let key = try run(
      "/usr/bin/openssl",
      [
        "req", "-x509", "-nodes", "-newkey", "rsa:2048",
        "-addext", "subjectAltName=DNS:relay.invalid", "-keyout", "key", "-out", "cert",
        "-subj", "/CN=relay.invalid", "-days", "1",
      ])
    key.waitUntilExit()
    XCTAssertEqual(key.terminationStatus, 0)
    let pipe = Pipe()
    let hash = try run(
      "/usr/bin/openssl",
      [
        "x509", "-in", "cert", "-noout", "-fingerprint", "-sha256",
      ], output: pipe)
    hash.waitUntilExit()
    XCTAssertEqual(hash.terminationStatus, 0)
    let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let pin = try XCTUnwrap(result.split(separator: "=").last)
      .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ":", with: "")
      .lowercased()
    let password = UUID().uuidString
    let port = Int.random(in: 26000...46000)
    let http = port + 1
    let server = try Hysteria.server(
      port: port, password: password, cert: folder.appendingPathComponent("cert").path,
      key: folder.appendingPathComponent("key").path)
    let check = try run(engine.path, ["run", "-test", "-c", "stdin:"], data: server)
    check.waitUntilExit()
    XCTAssertEqual(check.terminationStatus, 0)
    var fixture = try XCTUnwrap(JSONSerialization.jsonObject(with: server) as? JSON)
    var entries = try XCTUnwrap(fixture["inbounds"] as? [JSON])
    entries[0]["listen"] = "127.0.0.1"
    fixture["inbounds"] = entries
    var exits = try XCTUnwrap(fixture["outbounds"] as? [JSON])
    XCTAssertEqual(exits[0]["protocol"] as? String, "freedom")
    XCTAssertNil(exits[0]["settings"])
    // This one local fixture is the only private address allowed in the test exit.
    exits[0]["settings"] = [
      "finalRules": [
        ["action": "allow", "network": "tcp", "ip": ["127.0.0.1"], "port": String(http)] as JSON
      ]
    ]
    fixture["outbounds"] = exits
    let vps = try start(JSONSerialization.data(withJSONObject: fixture))
    let echo = try run(
      "/usr/bin/env",
      [
        "python3", "-c",
        """
        import http.server as h
        class Echo(h.BaseHTTPRequestHandler):
         def do_POST(self):
          body = self.rfile.read(int(self.headers["Content-Length"]))
          self.send_response(200)
          self.end_headers()
          self.wfile.write(body)
        h.ThreadingHTTPServer(("127.0.0.1", \(http)), Echo).serve_forever()
        """,
      ])
    func upload(_ auth: String, _ digest: String) throws -> Bool {
      let node = try Node.parse(
        "hysteria2://\(auth)@127.0.0.1:\(port)/?sni=relay.invalid&pinSHA256=\(digest)")
      let proxy = LocalProxy(port: port + 2)
      var mac = try Gateway.create(engine: engine)
      mac.listen = "127.0.0.1"
      mac.port = port + 3
      mac.sni = "localhost"
      mac.targetPort = http
      mac.clients = [Client(name: "local", proxy: proxy)]
      mac.nodes = [node]
      mac.route = node.tag
      let relay = try start(mac.config())
      defer {
        relay.terminate()
        relay.waitUntilExit()
      }
      let output = Pipe()
      let body = UUID().uuidString
      let request = try run(
        "/usr/bin/curl",
        [
          "-q", "-fsS", "--max-time", "3", "--noproxy", "", "--config", "-", "-x",
          "socks5h://127.0.0.1:\(proxy.port)", "-d", body, "http://127.0.0.1:\(http)/",
        ], data: Data("proxy-user = \"relay:\(proxy.password.uuidString)\"\n".utf8), output: output)
      request.waitUntilExit()
      XCTAssertTrue(vps.isRunning && echo.isRunning && relay.isRunning)
      return request.terminationStatus == 0
        && output.fileHandleForReading.readDataToEndOfFile() == Data(body.utf8)
    }
    XCTAssertTrue(try upload(password, pin))
    XCTAssertFalse(try upload(password, String(repeating: "a", count: 64)))
    XCTAssertFalse(try upload(UUID().uuidString, pin))
    XCTAssertTrue(try upload(password, pin))
  }
}
