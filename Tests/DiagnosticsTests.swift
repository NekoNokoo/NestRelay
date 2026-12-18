import Darwin
import XCTest

@testable import RelayCore

final class DiagnosticsTests: XCTestCase {
  func testLocalPortConflictAndReachability() async throws {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return XCTFail("socket: \(errno)") }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var size = socklen_t(address.sin_len)
    let result = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        guard Darwin.bind(fd, $0, size) == 0 else { return -1 as Int32 }
        return getsockname(fd, $0, &size)
      }
    }
    guard result == 0 else { return XCTFail("bind: \(errno)") }
    let port = Int(UInt16(bigEndian: address.sin_port))
    XCTAssertEqual(Diagnostics.portStatus(host: "127.0.0.1", port: port), .inUse)
    let before = await Diagnostics.latency(host: "127.0.0.1", port: port)
    XCTAssertNil(before)
    XCTAssertEqual(listen(fd, 5), 0)
    let after = await Diagnostics.latency(host: "127.0.0.1", port: port)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(after), 0)
    let report = await Diagnostics.report(
      host: "127.0.0.1", port: port,
      remoteHost: "localhost", remotePort: port, external: false)
    let text = report.joined(separator: "\n")
    for marker in ["IPv4", "IPv6", "DNS", "TCP", "\(port)", "CGNAT"] {
      XCTAssertTrue(text.contains(marker), "Missing \(marker)")
    }
    XCTAssertTrue(text.contains(" ms") || text.contains(" мс"))
    XCTAssertTrue(text.contains("127.0.0.1"))
    XCTAssertFalse(text.contains("ipify"))
  }

  func testInvalidPortAndHostAreNotProbedOrEchoed() async {
    for port in [-1, 0, 65536] {
      XCTAssertEqual(Diagnostics.portStatus(host: "::1", port: port), .invalid)
      let result = await Diagnostics.latency(host: "::1", port: port)
      XCTAssertNil(result)
    }
    let invalid = "vless://secret@localhost"
    let text = await Diagnostics.report(
      host: invalid, port: 443, remoteHost: invalid,
      remotePort: 443, external: false
    ).joined()
    XCTAssertFalse(text.contains("secret"))
  }

  func testSharedIPv4SpaceHasExactBoundaries() {
    for address in ["100.64.0.0", "100.127.255.255"] {
      XCTAssertTrue(Diagnostics.isSharedIPv4(address))
    }
    for address in ["100.63.255.255", "100.128.0.0", "192.168.1.2", "::1"] {
      XCTAssertFalse(Diagnostics.isSharedIPv4(address))
    }
  }

  func testExternalResponseAcceptsOnlyAnAddress() {
    XCTAssertEqual(Diagnostics.parseAddress("203.0.113.2\n"), "203.0.113.2")
    XCTAssertEqual(Diagnostics.parseAddress("2001:db8::2"), "2001:db8::2")
    XCTAssertNil(Diagnostics.parseAddress("1.2.3.4\nsecret"))
    XCTAssertNil(Diagnostics.parseAddress("127.0.0.1\u{0}extra"))
    XCTAssertNil(Diagnostics.parseAddress("<html>error</html>"))
  }
}
