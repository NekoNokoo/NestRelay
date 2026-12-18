import XCTest

@testable import RelayCore

final class AWGBridgeTests: XCTestCase {
  private let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".cache/xray")
  private let port = Int.random(in: 50000...59999)

  private func profile() throws -> String {
    let keys = (1...4).map { Data(repeating: UInt8($0), count: 32).base64EncodedString() }
    return try Amnezia.profile(
      output: (["RELAY_AWG_31"] + keys + ["123456"]).joined(separator: "\n"),
      host: "127.0.0.1", port: port)
  }

  func testOnlyLoopbackWithFreshSocksCredentials() throws {
    XCTAssertThrowsError(try AWGBridge(profile: "invalid", engine: engine))
    func password() throws -> String {
      let bridge = try AWGBridge(profile: profile(), engine: engine)
      XCTAssertTrue(bridge.alive)
      let outbound = bridge.outbound(tag: "test")
      XCTAssertEqual(outbound["protocol"] as? String, "socks")
      XCTAssertEqual(outbound["tag"] as? String, "test")
      let settings = try XCTUnwrap(outbound["settings"] as? JSON)
      let server = try XCTUnwrap((settings["servers"] as? [JSON])?.first)
      XCTAssertEqual(server["address"] as? String, "127.0.0.1")
      XCTAssertGreaterThan(try XCTUnwrap(server["port"] as? Int), 0)
      let login = try XCTUnwrap((server["users"] as? [JSON])?.first)
      XCTAssertEqual(login["user"] as? String, "relay")
      return try XCTUnwrap(login["pass"] as? String)
    }
    let first = try password()
    XCTAssertNotNil(UUID(uuidString: first))
    XCTAssertNotEqual(try password(), first)
  }

  func testSupervisorTracksRouteChangesAndRestartsDeadBridge() throws {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    let store = ServiceStore(root: root)
    try store.prepare()
    defer { try? FileManager.default.removeItem(at: root) }
    let supervisor = Supervisor(store: store, engine: engine)
    defer { supervisor.shutdown() }
    var gateway = try Gateway.create(engine: engine)
    gateway.listen = "127.0.0.1"
    gateway.sni = "localhost"
    gateway.port = Int.random(in: 40000...49000)
    gateway.clients = [Client(name: "test")]
    var node = Node(name: "local", host: "127.0.0.1", port: port, transport: "awg")
    node.amnezia = try profile()
    gateway.nodes = [node]
    XCTAssertTrue(supervisor.replace(with: gateway))
    XCTAssertTrue(supervisor.bridges.isEmpty)
    gateway.clients[0].route = node.tag
    XCTAssertTrue(supervisor.replace(with: gateway))
    let first = try XCTUnwrap(supervisor.bridges[node.id]?.pid)
    let xray = try XCTUnwrap(store.state?.pid)
    var bad = gateway
    bad.route = "absent"
    XCTAssertFalse(supervisor.replace(with: bad))
    XCTAssertEqual(supervisor.bridges[node.id]?.pid, first)
    XCTAssertEqual(kill(first, SIGKILL), 0)
    usleep(200_000)
    supervisor.step()
    let next = try XCTUnwrap(supervisor.bridges[node.id]?.pid)
    XCTAssertNotEqual(next, first)
    XCTAssertNotEqual(store.state?.pid, xray)
    XCTAssertTrue(store.state?.running == true)
    // Fail the commit after the new Xray has already bound its listeners.
    // The old configuration needs a fresh working bridge for rollback.
    try FileManager.default.createDirectory(at: store.active, withIntermediateDirectories: false)
    gateway.clients[0].route = ""
    XCTAssertFalse(supervisor.replace(with: gateway, persist: true))
    let restored = try XCTUnwrap(supervisor.bridges[node.id]?.pid)
    XCTAssertNotEqual(restored, next)
    XCTAssertEqual(kill(next, 0), -1)
    XCTAssertTrue(store.state?.running == true)
    XCTAssertTrue(supervisor.replace(with: gateway))
    XCTAssertTrue(supervisor.bridges.isEmpty)
    XCTAssertEqual(kill(restored, 0), -1)
  }
}
