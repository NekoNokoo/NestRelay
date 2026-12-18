import Foundation
import XCTest

@testable import RelayCore

final class AmneziaTests: XCTestCase {
  private let token = UUID().uuidString
  private var keys: [String] {
    (1...4).map { Data(repeating: UInt8($0), count: 32).base64EncodedString() }
  }
  private var output: String { (["RELAY_AWG_31"] + keys + ["123456"]).joined(separator: "\n") }

  func testGeneratesNative31ProfileFromConstrainedResponse() throws {
    let profile = try Amnezia.profile(output: output + "\n", host: "vps.example", port: 51820)
    XCTAssertTrue(profile.hasPrefix("[Interface]\nAddress = 10.252.42.2/32\n"))
    for line in [
      "PrivateKey = \(keys[0])", "[Peer]\nPublicKey = \(keys[1])", "PresharedKey = \(keys[2])",
      "HeaderProtectionKey = \(keys[3])", "RandomTrailers = 1", "ContentPaddingAddition = 1-48",
      "H1 = 123456-124455", "H4 = 3000123456-3000124455", "S4 = 16",
      "Endpoint = vps.example:51820", "AllowedIPs = 0.0.0.0/0, ::/0",
    ] {
      XCTAssertTrue(profile.contains(line + "\n"))
    }
    let v6 = try Amnezia.profile(output: output, host: "2001:db8::1", port: 443)
    XCTAssertTrue(v6.contains("Endpoint = [2001:db8::1]:443\n"))
  }

  func testRejectsMalformedResponsesAndShellInjection() {
    for bad in [
      output + "\nPostUp = command", output + "9999",
      output.replacingOccurrences(of: "31", with: "20"),
      output.replacingOccurrences(of: keys[0], with: keys[1]), String(output.dropLast(10)),
      output.replacingOccurrences(
        of: keys[0], with: Data(repeating: 0, count: 32).base64EncodedString()),
      output.replacingOccurrences(of: keys[1], with: "invalid"), output + "\u{0}",
    ] {
      XCTAssertThrowsError(try Amnezia.profile(output: bad, host: "vps.example", port: 443)) {
        XCTAssertFalse($0.localizedDescription.contains(self.keys[0]))
      }
    }
    for host in ["vps\nPostUp = whoami", "vps\u{0}.com", "2001:db8::1\u{0}x", "a:22"] {
      XCTAssertThrowsError(try Amnezia.profile(output: output, host: host, port: 443))
    }
    for port in [0, -1, 65536] {
      XCTAssertThrowsError(try Amnezia.preflight(port: port))
      XCTAssertThrowsError(try Amnezia.install(port: port, token: token))
      XCTAssertThrowsError(try Amnezia.profile(output: output, host: "vps.example", port: port))
    }
    for bad in ["", "x; echo", token + "\u{0}hi", token + "\n"] {
      XCTAssertThrowsError(try Amnezia.install(port: 443, token: bad))
      XCTAssertThrowsError(try Amnezia.rollback(token: bad))
    }
  }

  func testScriptsAreValidAndInstallationRequiresConsent() throws {
    let check = try Amnezia.preflight(port: 51820, installDocker: true)
    let install = try Amnezia.install(port: 51820, token: token)
    let withDocker = try Amnezia.install(port: 51820, token: token, installDocker: true)
    let rollback = try Amnezia.rollback(token: token)
    for script in [check, install, withDocker, rollback] {
      let bash = Process()
      bash.executableURL = URL(fileURLWithPath: "/bin/bash")
      bash.arguments = ["-n", "-c", script]
      try bash.run()
      bash.waitUntilExit()
      XCTAssertEqual(bash.terminationStatus, 0)
      XCTAssertFalse(script.contains("--privileged"))
      XCTAssertFalse(script.contains("rm -rf"))
    }
    XCTAssertFalse(check.contains("apt-get install"))
    XCTAssertFalse(install.contains("apt-get install"))
    XCTAssertTrue(withDocker.contains("apt-get install"))
    XCTAssertTrue(
      install.contains(
        "amneziavpn/amneziawg-go@sha256:e6ac67745f024e3e41a4897b8e72f090cd15c375e42c7e3e6f9c981e057edafd"
      ))
    XCTAssertTrue(install.contains("51820:51820/udp"))
    XCTAssertTrue(rollback.contains(token))
  }

  func testRollbackVerifiesDirectoryAndContainerOwnershipAndCanRetry() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let dir = root.appendingPathComponent("relay-awg")
    try manager.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }
    let marker = dir.appendingPathComponent("token")
    let removed = root.appendingPathComponent("removed")
    let config = dir.appendingPathComponent("awg0.conf")
    let extra = dir.appendingPathComponent("unrelated")
    try Data().write(to: config)
    func rollback(owner: String) throws -> Int32 {
      let script = try Amnezia.rollback(token: token)
        .replacingOccurrences(of: "dir=/opt/relay-awg", with: "dir=./relay-awg")
      guard !script.contains("/opt/") else { throw RelayError("Unisolated script") }
      let bash = Process()
      bash.currentDirectoryURL = root
      bash.executableURL = URL(fileURLWithPath: "/bin/bash")
      bash.environment = ["PATH": "/bin:/usr/bin"]
      bash.arguments = [
        "-c",
        """
        docker() {
          case "$1" in
            ps) echo container ;;
            inspect) echo \(owner) ;;
            rm) touch removed ;;
            *) exit 42 ;;
          esac
        }
        \(script)
        """,
      ]
      try bash.run()
      bash.waitUntilExit()
      return bash.terminationStatus
    }
    try Data("wrong".utf8).write(to: marker)
    XCTAssertEqual(try rollback(owner: token), 89)
    try Data(token.utf8).write(to: marker)
    XCTAssertEqual(try rollback(owner: "wrong"), 89)
    XCTAssertFalse(manager.fileExists(atPath: removed.path))
    XCTAssertTrue(manager.fileExists(atPath: config.path))
    try Data().write(to: extra)
    XCTAssertEqual(try rollback(owner: token), 89)
    XCTAssertTrue(manager.fileExists(atPath: extra.path))
    XCTAssertTrue(manager.fileExists(atPath: marker.path))
    try manager.removeItem(at: extra)
    XCTAssertEqual(try rollback(owner: token), 0)
    XCTAssertTrue(manager.fileExists(atPath: removed.path))
    XCTAssertFalse(manager.fileExists(atPath: dir.path))
    XCTAssertEqual(try rollback(owner: token), 0)
  }
}
