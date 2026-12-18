import XCTest

@testable import RelayCore

final class DeploymentTests: XCTestCase {
  func testValidationAndPlan() throws {
    var request = VPSRequest()
    request.sni = "ok.example; id"
    XCTAssertThrowsError(try request.preflight(sshPort: 22))
    request.sni = "sni.example"
    request.port = 22
    XCTAssertThrowsError(try request.preflight(sshPort: 22))
    request.port = 8443
    try checkSyntax(request.preflight(sshPort: 22))
    XCTAssertThrowsError(try request.inspection("debian x86_64"))
    XCTAssertThrowsError(try request.inspection("RELAY_CHECK debian i386 250"))
    let info = try request.inspection("RELAY_CHECK ubuntu x86_64 1024 1")
    XCTAssertThrowsError(
      try request.install(
        info: VPSInfo(os: "bad", arch: "x86_64", freeMB: 2048, hasDocker: true), sshPort: 22))
    XCTAssertThrowsError(
      try request.install(
        info: VPSInfo(os: "ubuntu", arch: "x86_64", freeMB: 2048, hasDocker: false), sshPort: 22))
    XCTAssertEqual(info.os, "ubuntu")
    XCTAssertEqual(info.freeMB, 1024)
    XCTAssertThrowsError(try request.inspection("RELAY_CHECK ubuntu aarch64 1"))
  }

  func testScriptsAndPublicResult() throws {
    var request = VPSRequest()
    request.sni = "example.org"
    let info = try request.inspection("RELAY_CHECK debian x86_64 2529 1")
    let script = try request.install(info: info, sshPort: 22)
    try checkSyntax(script)
    XCTAssertTrue(script.contains("sha256sum -c"))
    XCTAssertTrue(script.contains("DynamicUser=yes"))
    XCTAssertTrue(script.contains("systemd-run"))
    // The AWG entrypoint owns only its container namespace.
    let pieces = script.components(separatedBy: "RELAY_START")
    XCTAssertEqual(pieces.count, 3)
    XCTAssertFalse((pieces.first! + pieces.last!).contains("iptables"))
    XCTAssertFalse(script.contains("--network host"))
    XCTAssertFalse(script.contains("ufw "))
    XCTAssertTrue(
      script.contains("b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82"))
    try checkSyntax(request.rollback())
    try checkSyntax(request.commit())
    let result = "RELAY_READY " + Data(repeating: 8, count: 32).b64url
    let node = try request.node(output: result, host: "vps.example")
    XCTAssertEqual(node.host, "vps.example")
    XCTAssertEqual(node.flow, "xtls-rprx-vision")
    XCTAssertEqual(try Node.parse(node.link()).user, node.user)
    XCTAssertThrowsError(try request.node(output: "RELAY_READY x;id", host: "vps.example"))
    XCTAssertThrowsError(try request.node(output: result + "\nBAD", host: "vps.example"))
  }

  func testThreeOutputsAndPortConflicts() throws {
    var request = VPSRequest()
    let info = try request.inspection("RELAY_CHECK debian x86_64 2048 1")
    let keys = (1...4).map { Data(repeating: UInt8($0), count: 32).base64EncodedString() }
    let output =
      ([
        "RELAY_CHECK debian x86_64 2048 1",
        "RELAY_READY " + Data(repeating: 9, count: 32).b64url + " "
          + String(repeating: "a", count: 64), "RELAY_AWG_31",
      ] + keys + ["987654"]).joined(separator: "\n")
    let nodes = try request.profiles(output: output, host: "vps.example", info: info)
    XCTAssertEqual(nodes.map(\.protocolName), ["VLESS", "Hysteria 2", "AmneziaWG 3.1"])
    XCTAssertEqual(Set(nodes.compactMap(\.deployment)).count, 1)
    XCTAssertEqual(Set(nodes.map(\.id)).count, 3)
    XCTAssertThrowsError(
      try request.profiles(output: output + "\nextra", host: "vps.example", info: info))
    request.awgPort = request.hyPort
    XCTAssertThrowsError(try request.install(info: info, sshPort: 22))
    XCTAssertThrowsError(try request.inspection("RELAY_CHECK ubuntu aarch64 4096 1"))
  }

  func checkSyntax(_ script: String) throws {
    let p = Process()
    let input = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = ["-n"]
    p.standardInput = input
    try p.run()
    try input.fileHandleForWriting.write(contentsOf: Data(script.utf8))
    try input.fileHandleForWriting.close()
    p.waitUntilExit()
    XCTAssertEqual(p.terminationStatus, 0)
  }
}
