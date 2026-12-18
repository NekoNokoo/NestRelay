import XCTest

@testable import RelayCore

final class DiagnosisTests: XCTestCase {
  func testSSHClassifiesWithoutEchoingSecrets() {
    for (message, marker) in [
      ("Permission denied (publickey,password).", tr("пароль", "password")),
      ("ssh: Could not resolve hostname secret", "DNS"),
      ("Connection refused", tr("порт", "port")),
      ("Host key verification failed.", tr("отпечаток", "fingerprint")),
      ("Connection timed out", tr("время", "timed out")),
    ] {
      let text = SSH.failure(code: 255, stderr: "secret " + message).localizedDescription
      XCTAssertTrue(text.contains(marker), text)
      XCTAssertTrue(text.contains("255"))
      XCTAssertFalse(text.contains("secret"))
    }
    let text = SSH.failure(code: 1, stderr: "sudo: secret").localizedDescription
    XCTAssertTrue(text.contains("sudo"))
    XCTAssertFalse(text.contains("secret"))
  }

  func testExit142DoesNotImplySSHTimeout() {
    let text = SSH.failure(code: 142, stderr: "secret timed out").localizedDescription
    XCTAssertTrue(text.contains("142"))
    XCTAssertTrue(text.contains(tr("журнал", "logs")))
    XCTAssertFalse(text.contains("secret"))
    XCTAssertFalse(text.contains(tr("истекло", "timed out")))
  }

  func testIngressIsOptInAndLocalhostIsNotPublic() async {
    let report = await Diagnostics.report(
      host: "127.0.0.1", port: 8443, remoteHost: nil, remotePort: nil, external: false,
      ingressHost: "127.0.0.1")
    XCTAssertFalse(report.joined().contains("ipify"))
    XCTAssertFalse(report.joined().contains("NAT loopback"))
    for host in ["127.0.0.1", "::1", "localhost", "0.0.0.0", "::", "vless://secret"] {
      let line = await Diagnostics.ingress(host: host, port: 8443)
      XCTAssertTrue(line.contains(tr("укажите", "specify")), line)
      XCTAssertFalse(line.contains("secret"))
    }
  }
}
