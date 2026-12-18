import XCTest

@testable import RelayCore

final class RoutePreviewTests: XCTestCase {
  func testTemplateOmitsSecretsAndRejectsMissingNodes() throws {
    let client = Client(name: "Phone", route: "direct")
    var g = Gateway()
    g.nodes = [Node(), Node()]
    g.clients = [client]
    g.route = g.nodes[0].tag
    g.backups = [g.nodes[1].tag]
    g.privateKey = "secret-key"
    g.rules = [Rule(value: "example.org", action: g.route, client: client.id)]
    let data = try g.routeTemplate()
    let string = String(decoding: data, as: UTF8.self)
    for secret in [client.user.uuidString, g.privateKey, g.nodes[0].user.uuidString] {
      XCTAssertFalse(string.contains(secret))
    }
    var target = g
    target.route = "block"
    target.clients[0].route = ""
    target.backups = []
    target.rules = []
    XCTAssertEqual(try target.applyingRouteTemplate(data), g)
    target.nodes.removeLast()
    XCTAssertThrowsError(try target.applyingRouteTemplate(data))
  }

  func testRuleSetImportChecksReferencesAndAllocatesFreshIDs() throws {
    let g = Gateway()
    let rule = Rule(value: "a.test")
    let imported = try g.importRules(JSONEncoder().encode([rule, rule]))
    XCTAssertNotEqual(imported[0].id, imported[1].id)
    XCTAssertEqual(imported.map(\.value), ["a.test", "a.test"])
    for bad in [
      Rule(value: "a.test", action: "unknown"), Rule(value: "a.test", client: UUID()),
      Rule(field: "ip", value: "192.0.2.128/99"),
    ] {
      XCTAssertThrowsError(try g.importRules(JSONEncoder().encode([rule, bad])))
    }
  }

  func testClientRuleBeforeExplicitBindingAndDefault() throws {
    let c = Client(name: "Phone", route: "direct")
    var g = Gateway()
    g.clients = [c]
    g.rules = [
      Rule(value: "example.org", action: "block", client: c.id),
      Rule(field: "port", value: "443", action: "direct"),
    ]
    XCTAssertEqual(try g.preview("A.Example.ORG", port: 443, client: c.id), .rule(1, "block"))
    XCTAssertEqual(try g.preview("example.org", port: 443), .rule(2, "direct"))
    XCTAssertEqual(try g.preview("badexample.org", port: 80, client: c.id), .client("direct"))
    XCTAssertEqual(try g.preview("badexample.org", port: 80), .fallback("block"))
    XCTAssertThrowsError(try g.preview("https://example.org"))
  }

  func testCIDRAndIPFamily() throws {
    var g = Gateway()
    g.rules = [
      Rule(field: "ip", value: "192.0.2.128/25"), Rule(field: "ip", value: "2001:db8::/33"),
      Rule(field: "ip", value: "127.0.0.1"),
    ]
    XCTAssertEqual(try g.preview("192.0.2.128"), .rule(1, "block"))
    XCTAssertEqual(try g.preview("192.0.2.127"), .fallback("block"))
    XCTAssertEqual(try g.preview("2001:db8:77::1"), .rule(2, "block"))
    XCTAssertEqual(try g.preview("2001:db8:8000::2"), .fallback("block"))
    XCTAssertEqual(try g.preview("127.0.0.1"), .rule(3, "block"))
  }

  func testUncertainRuleStopsPreview() throws {
    var g = Gateway()
    g.rules = [
      Rule(field: "geoip", value: "private"), Rule(field: "protocol", value: "tls"),
      Rule(field: "geosite", value: "cn"), Rule(value: "example.org"),
    ]
    XCTAssertEqual(try g.preview("10.0.0.1"), .unknown(1))
    XCTAssertEqual(try g.preview("example.org"), .unknown(2))
    XCTAssertEqual(try g.preview("example.org", proto: "tls"), .rule(2, "block"))
    XCTAssertEqual(try g.preview("example.org", proto: "http"), .unknown(3))
  }

  func testRoutingEditsNeverDuplicatePrimaryOrClearOtherClientBindings() {
    let a = Node()
    let b = Node()
    let c = Client(name: "Phone")
    var g = Gateway()
    g.nodes = [a, b]
    g.clients = [c]
    g.route = a.tag
    g.backups = [b.tag]
    g.connect(b.tag, client: c.id)
    XCTAssertEqual(g.backups, [b.tag])
    g.connect(b.tag, client: nil)
    XCTAssertEqual(g.backups, [a.tag])
    g.connect("block", client: nil)
    XCTAssertEqual(g.backups, [])
    XCTAssertEqual(g.clients.first?.route, b.tag)
  }
}
