import XCTest

@testable import RelayCore

final class CoreTests: XCTestCase {
  let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".cache/xray")
  func testRoundTrip() throws {
    var g = try Gateway.create(engine: engine)
    let c = Client(name: "Телефон #1")
    g.host = "2001:db8::1"
    g.clients = [c]
    g.route = "direct"
    for kind in ["tcp", "xhttp"] {
      g.transport = kind
      let link = try g.link(c)
      let node = try Node.parse(link)
      XCTAssertEqual(node.host, g.host)
      XCTAssertEqual(node.name, c.name)
      XCTAssertEqual(node.user, c.user)
      XCTAssertEqual(node.transport, kind)
      XCTAssertEqual(node.key, g.publicKey)
      XCTAssertEqual(try Node.parse(node.link()).link(), link)
      for extra in ["&unknown=test", "&type=tcp", "&allowInsecure=1", "&bad"] {
        XCTAssertThrowsError(try Node.parse(link.replacingOccurrences(of: "#", with: extra + "#")))
      }
      try check(g)
    }
  }
  func check(_ g: Gateway) throws {
    let p = Process()
    let pipe = Pipe()
    p.executableURL = engine
    p.arguments = ["run", "-test", "-c", "stdin:"]
    p.standardInput = pipe
    let data = try g.config()
    try p.run()
    pipe.fileHandleForWriting.write(data)
    try pipe.fileHandleForWriting.close()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
  }
  func testFailClosed() throws {
    var g = try Gateway.create(engine: engine)
    XCTAssertThrowsError(try g.config())
    g.clients = [Client(name: "Test")]
    let n = try Node.parse(g.link(g.clients[0]))
    g.route = n.id.uuidString
    XCTAssertThrowsError(try g.config())
    g.nodes = [n]
    g.nodes[0].host = "remote.test"
    g.nodes[0].user = UUID()
    let data = try g.config()
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let out = try XCTUnwrap(json["outbounds"] as? [[String: Any]])
    XCTAssertEqual(out.first?["protocol"] as? String, "blackhole")
    XCTAssertFalse(out.contains { $0["protocol"] as? String == "freedom" })
    try check(g)
    g.clients[0].enabled = false
    XCTAssertFalse(
      String(decoding: try g.config(), as: UTF8.self).contains(g.clients[0].user.uuidString))
  }
  func testTLS() throws {
    let link =
      "vless://\(UUID())@example.org:443?type=xhttp&security=tls&sni=example.org&path=%2Ffoo%3Fx%3Da%26b&mode=auto#Example"
    let n = try Node.parse(link)
    XCTAssertEqual(n.path, "/foo?x=a&b")
    XCTAssertThrowsError(
      try Node.parse(link.replacingOccurrences(of: "security=tls", with: "security=none")))
    var g = try Gateway.create(engine: engine)
    g.clients = [Client(name: "Mac")]
    g.nodes = [n]
    g.route = n.id.uuidString
    try check(g)
  }
}
