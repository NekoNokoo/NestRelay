import XCTest

@testable import RelayCore

final class ServiceTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
  private var store: ServiceStore { ServiceStore(root: root) }

  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.removeItem(at: root)
    }
  }

  func testProtectedAtomicReplacement() throws {
    try store.prepare()
    let file = root.appendingPathComponent("secret")
    try ServiceStore.write(Data("old".utf8), to: file)
    let old = try FileHandle(forReadingFrom: file)
    defer { try? old.close() }
    try ServiceStore.write(Data("new".utf8), to: file)
    XCTAssertEqual(old.readDataToEndOfFile(), Data("old".utf8))
    XCTAssertEqual(try Data(contentsOf: file), Data("new".utf8))
    for (url, expected) in [(root, 0o700), (file, 0o600)] {
      let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
      XCTAssertEqual(attrs[.posixPermissions] as? Int, expected)
    }
  }

  func testRefusesSymlinkDirectory() throws {
    try FileManager.default.createSymbolicLink(
      at: root, withDestinationURL: root.deletingLastPathComponent())
    XCTAssertThrowsError(try store.prepare())
  }

  func testExclusiveController() throws {
    try store.prepare()
    try store.withLock {
      XCTAssertThrowsError(try store.withLock { XCTFail() })
    }
    XCTAssertEqual(try store.withLock { 42 }, 42)
  }

  func testRejectedCandidateRollsBackAndCrashRestarts() throws {
    let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".cache/xray")
    var g = try Gateway.create(engine: engine)
    g.listen = "127.0.0.1"
    g.sni = "localhost"
    g.port = Int.random(in: 40000...49000)
    g.clients = [Client(name: "test")]
    g.route = "direct"
    try store.prepare()
    let supervisor = Supervisor(store: store, engine: engine)
    defer { supervisor.shutdown() }
    let first = try store.submit(g)
    supervisor.step()
    let running = try XCTUnwrap(store.state)
    XCTAssertEqual(running.accepted, first)
    XCTAssertTrue(running.running)
    let pid = try XCTUnwrap(running.pid)
    XCTAssertEqual(kill(pid, SIGKILL), 0)
    usleep(200_000)
    supervisor.step()
    XCTAssertTrue(store.state?.running == true)
    XCTAssertNotEqual(store.state?.pid, pid)

    // Hold a loopback port. Xray validation succeeds but bind fails.
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(address.sin_len)
    try withUnsafeMutablePointer(to: &address) { ptr in
      try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        guard Darwin.bind(fd, $0, length) == 0, listen(fd, 1) == 0,
          getsockname(fd, $0, &length) == 0
        else { throw POSIXError(.EADDRINUSE) }
      }
    }
    let original = g.port
    g.port = Int(UInt16(bigEndian: address.sin_port))
    let failed = try store.submit(g)
    supervisor.step()
    XCTAssertEqual(store.state?.rejected, failed)
    XCTAssertTrue(store.state?.running == true)
    XCTAssertEqual(try store.load()?.port, original)
    XCTAssertFalse(store.logs().joined().contains(g.privateKey))
    var blocked = try XCTUnwrap(store.load())
    blocked.route = "block"
    XCTAssertTrue(supervisor.replace(with: blocked))
    XCTAssertEqual(store.state?.route, "block")
    XCTAssertEqual(try store.load()?.route, "direct")
    supervisor.shutdown()
    XCTAssertFalse(store.state?.running == true)
  }
}
