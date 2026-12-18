import XCTest

@testable import RelayCore

final class LanguageTests: XCTestCase {
  func testRussianFirstAndExplicitPreferences() {
    XCTAssertTrue(RelayLanguage.russian(nil, system: "en-US"))
    XCTAssertTrue(RelayLanguage.russian("ru", system: "en"))
    XCTAssertFalse(RelayLanguage.russian("en", system: "ru"))
    XCTAssertFalse(RelayLanguage.russian("auto", system: "fr-FR"))
    XCTAssertTrue(RelayLanguage.russian("auto", system: "ru-RU"))
  }

  func testTrafficLabelsRespectAppLanguage() {
    XCTAssertEqual(RelayLanguage.bytes(0, ru: true), "0 Б")
    XCTAssertEqual(RelayLanguage.bytes(1500, ru: true), "1,5 КБ")
    XCTAssertEqual(RelayLanguage.bytes(1_250_000, ru: false), "1.25 MB")
    XCTAssertEqual(RelayLanguage.bytes(2_000_000_000, ru: true), "2 ГБ")
  }

  func testExistingLogLinesSwitchLanguageWithoutChangingStorage() {
    let line = "2026-12-17T09:00:00Z Configuration accepted"
    let entry = RelayEvent(line)
    XCTAssertNotNil(entry.date)
    XCTAssertEqual(entry.message(ru: true), "Настройки применены")
    XCTAssertEqual(entry.message(ru: false), "Configuration accepted")
    XCTAssertEqual(RelayEvent("Новая запись").message(ru: true), "Новая запись")
    XCTAssertTrue(RelayEvent("TCP probes failed · blocked").warning)
  }
}
