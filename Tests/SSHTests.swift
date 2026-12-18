import XCTest

@testable import RelayCore

final class SSHTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
    "SSH " + UUID().uuidString)
  private let sample =
    "[127.0.0.1]:2222 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"

  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: root.path) {
      try FileManager.default.removeItem(at: root)
    }
  }

  private func parse(_ line: String, port: Int = 2222) throws -> SSHServerKey {
    try SSH.parse(line, host: "127.0.0.1", port: port, root: root)
  }

  func testTrustIsExplicitBoundToEndpointAndNeverOverwrittenByStaleScan() throws {
    let other = sample.replacingOccurrences(of: "HR4f", with: "HR4e")
    let first = try parse(sample)
    let stale = try parse(other)
    XCTAssertFalse(first.trusted)
    XCTAssertEqual(first.fingerprint, "SHA256:ZkAslGjFiUHdGf/WUL8rQvkib4PTvQatUV0OUQSncCA")
    try SSH.trust(first, root: root)
    XCTAssertTrue(try parse(sample).trusted)
    XCTAssertFalse(try parse(sample, port: 2223).trusted)
    XCTAssertThrowsError(try parse(other))
    XCTAssertThrowsError(try SSH.trust(stale, root: root))
    XCTAssertTrue(try parse(sample).trusted)
    XCTAssertThrowsError(try parse("invalid host !"))
  }

  func testPastedPrivateKeyEnvelopes() throws {
    for label in [
      "OPENSSH PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY",
      "ENCRYPTED PRIVATE KEY",
    ] {
      let body = "-----BEGIN \(label)-----\nQUJDRA==\n-----END \(label)-----"
      let paste = "  \r\n" + body.replacingOccurrences(of: "\n", with: "\r\n") + "  "
      let key = try PastedSSHKey(paste)
      XCTAssertTrue(key.data == Data((body + "\n").utf8))
      XCTAssertFalse(String(reflecting: key).contains("QUJDRA"))
    }
  }

  func testPastedKeyRejectsIncompletePublicAndMultipleKeys() {
    let start = "-----BEGIN OPENSSH PRIVATE KEY-----\n"
    let end = "-----END OPENSSH PRIVATE KEY-----"
    let sample = start + "QUJDRA==\n" + end
    for text in [
      "", "ssh-ed25519 QUJDRA==", start + end, start + "abc", sample + "\n" + sample,
      start + "QUJDRA==\n-----END RSA PRIVATE KEY-----", sample + "\0",
      "-----BEGIN PUBLIC KEY-----\nQUJDRA==\n-----END PUBLIC KEY-----",
      start + String(repeating: "x", count: 131072) + "\n" + end,
    ] {
      XCTAssertThrowsError(try PastedSSHKey(text)) { error in
        XCTAssertFalse(error.localizedDescription.contains("QUJDRA"))
      }
    }
  }

  func testRejectsUnsafeInputsBeforeConnecting() throws {
    for host in ["-oProxyCommand=x", "127.0.0.1\nexample.org", "127.0.0.1\0test", "*.example.org"] {
      XCTAssertThrowsError(try SSH.scan(host: host, port: 22, root: root))
    }
    var login = SSHLogin(
      host: "127.0.0.1", port: 2222, user: "root", key: nil, secret: "pw", sudoPassword: "")
    let key = try parse(sample)
    func refused() {
      XCTAssertThrowsError(try SSH.execute(login, key: key, script: "true", timeout: 2, root: root))
      {
        XCTAssertFalse($0.localizedDescription.contains("255"))
      }
    }
    refused()
    try SSH.trust(key, root: root)
    login.port = 0
    refused()
    login.port = 2222
    login.user = "-oControlMaster"
    refused()
    login.user = "deploy"
    login.sudoPassword = "pw\nfalse"
    refused()
    login.sudoPassword = ""
    login.secret = ""
    refused()
  }
}
