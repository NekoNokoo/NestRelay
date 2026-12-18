import Foundation
import XCTest

@testable import RelayCore

final class BatchTests: XCTestCase {
  private func profiles(_ host: String) throws -> [Node] {
    let request = VPSRequest()
    let check = "RELAY_CHECK debian x86_64 2048 1"
    let keys = (1...4).map { Data(repeating: UInt8($0), count: 32).base64EncodedString() }
    let ready =
      "RELAY_READY " + Data(repeating: 9, count: 32).b64url
      + " " + String(repeating: "a", count: 64)
    let output = ([check, ready, "RELAY_AWG_31"] + keys + ["987654"]).joined(separator: "\n")
    return try request.profiles(output: output, host: host, info: request.inspection(check))
  }

  func testLegacyRecoveryAndAtomicAppend() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let a = try profiles("a.example")
    let b = try profiles("b.example")
    try JSONEncoder().encode(a).write(to: file)
    XCTAssertEqual(try VPSRequest.recover(from: file), a)
    XCTAssertThrowsError(try VPSRequest.append(b, to: file, previous: []))
    let previous = Set(a.compactMap(\.deployment))
    XCTAssertThrowsError(try VPSRequest.append(a, to: file, previous: previous))
    XCTAssertThrowsError(try VPSRequest.append(Array(b.prefix(2)), to: file, previous: previous))
    try VPSRequest.append(b, to: file, previous: previous)
    XCTAssertEqual(try VPSRequest.recover(from: file), a + b)
  }

  func testIndependentFailures() throws {
    var visited = [String]()
    let hosts = ["a.example", "b.example", "c.example"]
    let results = VPSBatch.run(hosts) { host in
      visited.append(host)
      if host == hosts[1] { throw POSIXError(.EIO) }
      return try profiles(host)
    }
    XCTAssertEqual(visited, hosts)
    XCTAssertEqual(results.flatMap(\.nodes).count, 6)
    XCTAssertEqual(results.map { $0.error != nil }, [false, true, false])
  }
}
