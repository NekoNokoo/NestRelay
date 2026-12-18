import XCTest

@testable import RelayCore

final class AutoTests: XCTestCase {
  func testScopeAndManualOverride() throws {
    var g = Gateway()
    let a = Node(host: "A.example")
    let b = Node(host: "b.example")
    g.nodes = [a, b]
    g.backups = [b.tag]
    g.enableAuto("a.example")
    XCTAssertEqual(g.autoCandidates, [a])
    XCTAssertEqual(g.route, "block")
    XCTAssertTrue(g.backups.isEmpty)
    g.connect(b.tag, client: nil)
    XCTAssertNil(g.automatic)
    g.enableAuto("*")
    XCTAssertEqual(g.autoCandidates, [a, b])
    let old = try JSONEncoder().encode(Gateway())
    XCTAssertNil(try JSONDecoder().decode(Gateway.self, from: old).automatic)
  }
  func testHysteresisLossAndRecovery() {
    var picker = AutoPicker()
    XCTAssertEqual(picker.choose(["a": 100, "b": 120]), "a")
    XCTAssertEqual(picker.choose(["a": 200, "b": 20]), "a")
    XCTAssertEqual(picker.choose(["a": 200, "b": 20]), "b")
    XCTAssertEqual(picker.choose(["a": 100, "b": nil]), "b")
    XCTAssertEqual(picker.choose(["a": 100, "b": nil]), "a")
    XCTAssertEqual(picker.choose(["a": nil, "b": nil]), "block")
    XCTAssertEqual(picker.choose(["a": nil, "b": 200]), "b")
    XCTAssertEqual(picker.history["b"]?.count, 5)
  }

  func testServiceRuntimeChoiceDoesNotPersistOrAllowDirect() throws {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ServiceStore(root: root)
    try store.prepare()
    let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".cache/xray")
    var g = try Gateway.create(engine: engine)
    g.listen = "127.0.0.1"
    g.port = Int.random(in: 40000...49000)
    g.sni = "localhost"
    g.clients = [Client(name: "test")]
    g.nodes = [Node(host: "127.0.0.1", security: "tls", sni: "localhost")]
    g.enableAuto("127.0.0.1")
    let supervisor = Supervisor(store: store, engine: engine)
    defer { supervisor.shutdown() }
    XCTAssertTrue(supervisor.replace(with: g, persist: true))
    var selected = g
    selected.route = g.nodes[0].tag
    XCTAssertTrue(supervisor.replace(with: selected))
    XCTAssertEqual(store.state?.route, selected.route)
    XCTAssertEqual(try store.load(), g)
    selected.route = "direct"
    XCTAssertThrowsError(try selected.config())
    // Simulate a write failure exactly when the last healthy exit disappears.
    let obstacle = root.appendingPathComponent("runtime.json")
    try FileManager.default.createDirectory(at: obstacle, withIntermediateDirectories: false)
    XCTAssertFalse(supervisor.replace(with: g))
    XCTAssertEqual(store.state?.route, "block")
    XCTAssertNil(store.state?.pid)
    try FileManager.default.removeItem(at: obstacle)
    XCTAssertTrue(supervisor.replace(with: g))
    XCTAssertEqual(store.state?.route, "block")
    let template = try g.routeTemplate()
    XCTAssertFalse(String(decoding: template, as: UTF8.self).contains("127.0.0.1"))
    XCTAssertEqual(try g.applyingRouteTemplate(template).automatic, g.automatic)
  }

  func testSixExitsOver1440SyntheticRounds() {
    var picker = AutoPicker()
    let tags = (0..<6).map { "node-\($0)" }
    for minute in 0..<1440 {
      let live = minute % 120
      var samples: [String: Int?] = [:]
      for (i, tag) in tags.enumerated() {
        let reachable = live < 100 && (live < 50 ? i < 3 : i >= 3)
        samples[tag] = .some(reachable ? 100 + i * 10 : nil)
      }
      let route = picker.choose(samples)
      if live >= 100 {
        XCTAssertEqual(route, "block")
      } else if live != 50 {
        XCTAssertTrue((live < 50 ? tags.prefix(3) : tags.suffix(3)).contains(route))
      }
      XCTAssertTrue(picker.history.values.allSatisfy { $0.count <= 5 })
    }
  }
}
