import Security
import XCTest

@testable import RelayCore

final class MobileTransportTests: XCTestCase {
  private var config = MobileConfig(
    address: "192.168.1.20", prefix: 24, port: 8443, host: "relay.local",
    identity: String(repeating: "a", count: 64))

  func testPrivateSubnet() throws {
    try config.validate()
    XCTAssertTrue(config.allows("192.168.1.3"))
    XCTAssertFalse(config.allows("192.168.2.3"))
    for invalid in ["0.0.0.0", "127.0.0.1", "8.8.8.8", "192.168.1.20%en0", "::"] {
      config.address = invalid
      XCTAssertThrowsError(try config.validate())
    }
  }

  func testInvalidConfiguration() {
    for invalid in ["", "relay/path", "-bad", "relay:1234", "user@relay", "relay\r\n"] {
      config.host = invalid
      XCTAssertThrowsError(try config.validate())
    }
    config.host = "relay.local"
    config.prefix = 8
    XCTAssertThrowsError(try config.validate())
    config.prefix = 24
    config.identity = ""
    XCTAssertThrowsError(try config.validate())
  }

  func testFragmentedPostAndOrigin() throws {
    let start = "POST /api HTTP/1.1\r\nHost: relay.local:8443\r\nContent-Length: 2\r\n"
    func parse(_ fields: String, _ body: String = "{}") throws -> MobileRequest? {
      try MobileRequest.parse(Data((start + fields + "\r\n" + body).utf8), config)
    }
    let origin = "Origin: https://relay.local:8443\r\n"
    XCTAssertNil(try parse(origin, "{"))
    XCTAssertEqual(try parse(origin)?.body, Data("{}".utf8))
    XCTAssertThrowsError(try parse(""))
    XCTAssertThrowsError(try parse("Origin: https://foreign\r\n"))
    XCTAssertThrowsError(try parse(origin + "content-length: 2\r\n"))
    XCTAssertThrowsError(try parse(origin + "Transfer-Encoding: chunked\r\n"))
    XCTAssertThrowsError(try parse(origin, "{}extra"))
  }

  func testGetHostAndBounds() throws {
    let start = "GET / HTTP/1.1\r\nHost: "
    func parse(_ host: String) throws -> MobileRequest? {
      try MobileRequest.parse(Data((start + host + "\r\n\r\n").utf8), config)
    }
    XCTAssertEqual(try parse("relay.local:8443")?.path, "/")
    XCTAssertThrowsError(try parse("evil"))
    XCTAssertThrowsError(try parse("relay.local:8443\r\nhost: relay.local:8443"))
    XCTAssertThrowsError(try MobileRequest.parse(Data(repeating: 65, count: 20000), config))
  }
}

extension MobileTransportTests {
  func testDisposableTLS() throws {
    guard #available(macOS 15, *) else { throw XCTSkip("Requires in-memory PKCS12 import") }
    let files = FileManager.default
    let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: dir) }
    func run(_ executable: String, _ arguments: [String]) throws -> Data {
      let task = Process()
      task.executableURL = URL(fileURLWithPath: "/usr/bin/" + executable)
      task.currentDirectoryURL = dir
      task.arguments = arguments
      let pipe = Pipe()
      task.standardOutput = pipe
      try task.run()
      let data = pipe.fileHandleForReading.readDataToEndOfFile()
      task.waitUntilExit()
      XCTAssertEqual(task.terminationStatus, 0)
      return data
    }
    try """
    [req]
    distinguished_name = dn
    prompt = no
    x509_extensions = server
    [dn]
    CN = localhost
    [server]
    subjectAltName = DNS:localhost
    extendedKeyUsage = serverAuth
    """.write(to: dir.appendingPathComponent("tls.conf"), atomically: true, encoding: .utf8)
    _ = try run(
      "openssl",
      [
        "req", "-config", "tls.conf", "-x509", "-nodes", "-days", "1",
        "-newkey", "rsa:2048", "-keyout", "key", "-out", "cert", "-sha256",
      ])
    let p12 = try run(
      "openssl", ["pkcs12", "-export", "-in", "cert", "-inkey", "key", "-passout", "pass:test"])
    let options: [CFString: Any] = [
      kSecImportToMemoryOnly: true, kSecImportExportPassphrase: "test",
    ]
    var items: CFArray?
    let result = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
    XCTAssertEqual(result, errSecSuccess)
    let record = try XCTUnwrap((items as? [[CFString: Any]])?.first)
    let identity = try XCTUnwrap(record[kSecImportItemIdentity]) as! SecIdentity
    let port = Int.random(in: 49152...65535)
    let server = try MobileTransport(loopbackPort: port, identity: identity) { _, path, _, _ in
      (200, [:], Data(path.utf8))
    }
    defer { server.stop() }
    for _ in 0..<100 where server.status == "starting" { Thread.sleep(forTimeInterval: 0.02) }
    guard server.status == "ready" else { return XCTFail(server.status) }
    let client = """
      import http.client, socket, ssl, sys
      ctx = ssl.create_default_context(cafile="cert")
      ctx.minimum_version = ssl.TLSVersion.TLSv1_3
      with socket.create_connection(("127.0.0.1", \(port)), timeout=5) as sock:
          with ctx.wrap_socket(sock, server_hostname="localhost") as tls:
              assert tls.version() == "TLSv1.3"
              tls.sendall(b"GET /probe HTTP/1.1\\r\\nHost: localhost:\(port)\\r\\n\\r\\n")
              response = http.client.HTTPResponse(tls)
              response.begin()
              assert response.status == 200 and response.getheader("Cache-Control") == "no-store"
              sys.stdout.buffer.write(response.read())
      """
    let reply = try run("env", ["python3", "-I", "-c", client])
    XCTAssertEqual(reply, Data("/probe".utf8))
  }
}
