import XCTest

@testable import RelayCore

final class BackupTests: XCTestCase {
  private let secret = Data("VLESS secret 03293b28-aa19-4efa-ba95-b74e3bf41829".utf8)
  private let password = "🐈 Надёжный\u{0}пароль"

  func testRoundTripWithUnicodePasswordAndFreshSalt() throws {
    let first = try Backup.seal(secret, password: password)
    let second = try Backup.seal(secret, password: password)
    XCTAssertNil(first.range(of: secret))
    XCTAssertNotEqual(first, second)
    XCTAssertEqual(try Backup.open(first, password: password), secret)
    XCTAssertEqual(try Backup.open(second, password: password), secret)
  }

  func testWrongPasswordIncludingChangeAfterNULFails() throws {
    let data = try Backup.seal(secret, password: password)
    XCTAssertThrowsError(try Backup.open(data, password: "🐈 Надёжный\u{0}другой"))
  }

  func testMissingPasswordIsRejected() {
    XCTAssertThrowsError(try Backup.seal(secret, password: ""))
    XCTAssertThrowsError(try Backup.seal(secret, password: "  \t"))
  }

  func testTamperingWithHeaderCiphertextOrTagFails() throws {
    let data = try Backup.seal(secret, password: password)
    for offset in [0, data.count / 2, data.count - 1] {
      var changed = data
      changed[offset] ^= 1
      XCTAssertThrowsError(try Backup.open(changed, password: password))
    }
    XCTAssertThrowsError(try Backup.open(data.dropLast(), password: password))
    XCTAssertThrowsError(try Backup.open(Data(), password: password))
  }
}
