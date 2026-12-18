import XCTest

@testable import RelayCore

final class FailoverTests: XCTestCase {
  func testHysteresis() {
    var f = Selection()
    let group = ["a", "b", "c"]
    XCTAssertEqual(f.choose(group, live: ["b", "c"]), "a")
    XCTAssertEqual(f.choose(group, live: ["b", "c"]), "b")
    XCTAssertEqual(f.choose(group, live: ["a", "b"]), "b")
    XCTAssertEqual(f.choose(group, live: ["b"]), "b")
    XCTAssertEqual(f.choose(group, live: ["a", "b"]), "b")
    XCTAssertEqual(f.choose(group, live: ["a", "b"]), "b")
    XCTAssertEqual(f.choose(group, live: ["a", "b"]), "a")
    XCTAssertEqual(f.choose(group, live: []), "a")
    XCTAssertEqual(f.choose(group, live: []), "block")
    XCTAssertEqual(f.choose(group, live: ["c"]), "block")
    XCTAssertEqual(f.choose(group, live: ["c"]), "block")
    XCTAssertEqual(f.choose(group, live: ["c"]), "c")
  }
}
