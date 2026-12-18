import XCTest

@testable import RelayCore

final class RegionalTests: XCTestCase {
  func testPinnedDataAndScope() throws {
    XCTAssertEqual(try RegionalList.basic.domains().count, 1077)
    XCTAssertEqual(try RegionalList.extended.domains().count, 1526)
    XCTAssertThrowsError(try RegionalList.extended.read(Data("domain:ru".utf8)))
    var g = Gateway()
    let a = Client(name: "a")
    let b = Client(name: "b")
    g.clients = [a, b]
    XCTAssertEqual(try g.preview("login.gosuslugi.ru", client: a.id), .fallback("block"))
    g.regional = RegionalPolicy(list: .extended, client: a.id)
    XCTAssertEqual(try g.preview("LOGIN.GOSUSLUGI.RU", client: a.id), .regional("gosuslugi.ru"))
    XCTAssertEqual(try g.preview("gosuslugi.ru", client: a.id), .regional("gosuslugi.ru"))
    XCTAssertEqual(try g.preview("gosuslugi.ru", client: b.id), .fallback("block"))
    for other in ["notgosuslugi.ru", "gosuslugi.ru.example.com", "198.51.100.1", "example.org"] {
      XCTAssertEqual(try g.preview(other, client: a.id), .fallback("block"))
    }
    g.rules = [Rule(field: "domain", value: "gosuslugi.ru", action: "block")]
    XCTAssertEqual(try g.preview("login.gosuslugi.ru", client: a.id), .rule(1, "block"))
  }

  func testGroupOrderAndProfilePersistence() throws {
    let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".cache/xray")
    var g = try Gateway.create(engine: engine)
    g.clients = [Client(name: "a", proxy: LocalProxy(port: 13110))]
    g.regional = RegionalPolicy(list: .basic, client: g.clients[0].id)
    g.rules = [Rule(field: "domain", value: "example.org", action: "block")]
    let data = try g.config()
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
    let routing = try XCTUnwrap(object["routing"] as? JSON)
    let rules = try XCTUnwrap(routing["rules"] as? [JSON])
    XCTAssertEqual(rules[0]["outboundTag"] as? String, "block")
    XCTAssertEqual((rules[1]["domain"] as? [String])?.count, 1077)
    XCTAssertEqual(rules[1]["user"] as? [String], [g.clients[0].email])
    XCTAssertEqual(rules[2]["inboundTag"] as? [String], ["local-" + g.clients[0].id.uuidString])
    XCTAssertEqual(rules.last?["outboundTag"] as? String, "block")
    let restored = try JSONDecoder().decode(Gateway.self, from: JSONEncoder().encode(g))
    XCTAssertEqual(restored, g)
    var old = g
    old.regional = nil
    XCTAssertEqual(try old.applyingRouteTemplate(g.routeTemplate()).regional, g.regional)
    g.regional?.client = UUID()
    XCTAssertThrowsError(try g.config())
  }
}
