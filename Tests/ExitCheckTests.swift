import Darwin
import XCTest

@testable import RelayCore

final class ExitCheckTests: XCTestCase {
  private let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent(".cache/xray")

  func testUnknownOrDisabledClientCannotStartCheck() throws {
    var gateway = try Gateway.create(engine: engine)
    let client = Client(name: "test")
    XCTAssertThrowsError(try ExitCheck.address(gateway: gateway, client: client, engine: engine))
    gateway.clients = [client]
    gateway.clients[0].enabled = false
    XCTAssertThrowsError(try ExitCheck.address(gateway: gateway, client: client, engine: engine))
  }

  func testOnlyLoopbackVLESSOutboundForSelectedClient() throws {
    var gateway = try Gateway.create(engine: engine)
    gateway.host = "unreachable.invalid"
    gateway.clients = [Client(name: "a"), Client(name: "b")]
    let client = gateway.clients[1]
    for (listen, target) in [("0.0.0.0", "127.0.0.1"), ("::", "::1")] {
      gateway.listen = listen
      let node = try ExitCheck.profile(gateway: gateway, client: client)
      XCTAssertEqual(node.user, client.user)
      XCTAssertEqual(node.host, target)
      XCTAssertEqual(node.port, gateway.port)
      XCTAssertEqual(node.sni, gateway.sni)
      XCTAssertEqual(node.key, gateway.publicKey)
    }
  }

  func testLoopbackProxyRequiresAuthenticationAndStopsOnError() throws {
    var gateway = try Gateway.create(engine: engine)
    let client = Client(name: "test")
    gateway.clients = [client]
    let profile = try ExitCheck.profile(gateway: gateway, client: client)
    enum Interrupted: Error { case stop }
    var port = 0
    do {
      try ExitCheck.withProxy(profile: profile, engine: engine) { proxy in
        port = proxy.port
        XCTAssertEqual(try self.negotiate(port, [5, 1, 0]), [5, 255])
        XCTAssertEqual(try self.negotiate(port, [5, 2, 0, 2]), [5, 2])
        throw Interrupted.stop
      }
    } catch Interrupted.stop {}
    XCTAssertGreaterThan(port, 0)
    XCTAssertThrowsError(try negotiate(port, [5, 1, 0]))
  }

  func testAnotherProcessCannotClaimProbePort() throws {
    try withListener { _, port in
      XCTAssertTrue(ExitCheck.listening(pid: getpid(), port: port))
      XCTAssertFalse(ExitCheck.listening(pid: -1, port: port))
    }
  }

  func testCurlReachesLocalGatewayAndFailsWhenHandshakeIsRejected() throws {
    try withListener { fd, port in
      var gateway = try Gateway.create(engine: engine)
      gateway.port = port
      gateway.sni = "localhost"
      let client = Client(name: "test")
      gateway.clients = [client]
      // The loopback listener terminates the first TLS handshake. It never forwards.
      let received = expectation(description: "Xray contacted the local gateway")
      DispatchQueue.global().async {
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard poll(&event, 1, 5000) > 0 else { return }
        let incoming = accept(fd, nil, nil)
        guard incoming >= 0 else { return }
        defer { close(incoming) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(
          incoming, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var byte: UInt8 = 0
        if recv(incoming, &byte, 1, 0) == 1, byte == 0x16 { received.fulfill() }
      }
      XCTAssertThrowsError(try ExitCheck.address(gateway: gateway, client: client, engine: engine))
      wait(for: [received], timeout: 6)
    }
  }

  private func withListener(_ body: (Int32, Int) throws -> Void) throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(address.sin_len)
    let bound = withUnsafeMutablePointer(to: &address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
      }
    }
    guard bound, listen(fd, 1) == 0 else { throw POSIXError(.EIO) }
    try body(fd, Int(UInt16(bigEndian: address.sin_port)))
  }

  // Stop at SOCKS method negotiation. No target or external request is sent.
  private func negotiate(_ port: Int, _ data: [UInt8]) throws -> [UInt8] {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = UInt16(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let result = withUnsafePointer(to: address) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(address.sin_len))
      }
    }
    guard result == 0 else { throw POSIXError(.ECONNREFUSED) }
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var bytes = [UInt8](repeating: 0, count: 2)
    guard send(fd, data, data.count, 0) == data.count, recv(fd, &bytes, 2, MSG_WAITALL) == 2
    else { throw POSIXError(.EIO) }
    return bytes
  }
}
