import XCTest

@testable import RelayCore

final class MobileTests: XCTestCase {
  func testSelection() throws {
    var g = Gateway()
    let node = Node(host: "private.example")
    g.nodes = [node]
    let v = try g.mobileVersion()
    XCTAssertThrowsError(try g.mobileChange("direct", version: v))
    XCTAssertThrowsError(try g.mobileChange(node.tag, version: "stale"))
    XCTAssertEqual(try g.mobileChange(node.tag, version: v).route, node.tag)
    XCTAssertEqual(try g.mobileChange("*", version: v).automatic, "*")
    XCTAssertEqual(try g.mobileChange("auto-" + node.tag, version: v).automatic, node.host)
    g.name += "2"
    XCTAssertNotEqual(try g.mobileVersion(), v)
  }

  func testApproval() throws {
    let browser = UUID()
    var state = MobileAccess()
    let code = state.invite()
    XCTAssertNil(try state.pair(code, browser: browser))
    XCTAssertThrowsError(try state.pair("wrong", browser: browser))
    try state.approve(XCTUnwrap(state.pending))
    let token = try XCTUnwrap(state.pair(code, browser: browser))
    XCTAssertThrowsError(try state.pair(code, browser: browser))
    XCTAssertTrue(state.valid(token))
    let encoded = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
    XCTAssertFalse(encoded.contains(code))
    XCTAssertFalse(encoded.contains(token))
    state.devices.removeAll()
    XCTAssertFalse(state.valid(token))
    let second = state.invite()
    state.until = .distantPast
    XCTAssertThrowsError(try state.pair(second, browser: browser))
  }
}

extension MobileTests {
  func testAPIAndRollback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ServiceStore(root: root)
    let admin = MobileAdmin(store: store)
    XCTAssertNil(admin.snapshot().config)
    let config = MobileConfig(
      address: "192.168.2.20", prefix: 24, port: 9443, host: "relay.local",
      identity: String(repeating: "a", count: 64))
    try admin.configure(config)
    let api = MobileAPI(admin: admin, generation: try admin.read().generation)
    let engine = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appendingPathComponent(".cache/xray")
    var g = try Gateway.create(engine: engine)
    g.listen = "127.0.0.1"
    g.sni = "localhost"
    g.port = Int.random(in: 40000...49000)
    g.clients = [Client(name: "demo")]
    g.nodes = [Node(host: "127.0.0.1", security: "tls", sni: "localhost")]
    let supervisor = Supervisor(store: store, engine: engine)
    defer { supervisor.shutdown() }
    XCTAssertTrue(supervisor.replace(with: g, persist: true))
    var headers = ["content-type": "application/json", "origin": config.origin]
    let code = try admin.invite()
    let payload = try JSONEncoder().encode(["code": code, "browser": UUID().uuidString])
    let different = try JSONEncoder().encode(["code": code, "browser": UUID().uuidString])
    XCTAssertEqual(api.handle("GET", "/status", [:], Data()).0, 401)
    XCTAssertEqual(api.handle("POST", "/pair", [:], payload).0, 403)
    XCTAssertEqual(api.handle("POST", "/pair", headers, payload).0, 202)
    try admin.approve(XCTUnwrap(admin.snapshot().pending))
    XCTAssertEqual(api.handle("POST", "/pair", headers, different).0, 403)
    let session = api.handle("POST", "/pair", headers, payload)
    let cookie = try XCTUnwrap(session.1["Set-Cookie"])
    XCTAssertTrue(cookie.contains("HttpOnly"))
    headers["cookie"] = cookie.components(separatedBy: ";")[0]
    let status = api.handle("GET", "/status", headers, Data())
    XCTAssertEqual(status.0, 200)
    for secret in [g.privateKey, g.clients[0].user.uuidString, g.nodes[0].user.uuidString] {
      XCTAssertFalse(String(decoding: status.2, as: UTF8.self).contains(secret))
    }
    let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: status.2) as? [String: Any])
    let job = MobileJob(id: UUID(), version: try g.mobileVersion(), mode: g.nodes[0].tag)
    let body = try JSONEncoder().encode(job)
    XCTAssertEqual(api.handle("POST", "/switch", headers, body).0, 403)
    headers["x-csrf"] = obj["csrf"] as? String
    XCTAssertEqual(api.handle("POST", "/switch", headers, body).0, 202)
    XCTAssertEqual(api.handle("POST", "/switch", headers, body).0, 202)
    XCTAssertEqual(try admin.read().history.count, 1)
    _ = MobileController(store: store)
    XCTAssertNil(try admin.read().job)
    XCTAssertEqual(try admin.read().result, "failed")
    let next = try g.mobileChange(job.mode, version: job.version)
    let proxy = ExitCheck.Proxy(port: 12345)
    let rendered = try next.config(probe: proxy)
    let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: rendered) as? JSON)
    let inbound = try XCTUnwrap((parsed["inbounds"] as? [JSON])?.last)
    XCTAssertEqual(inbound["listen"] as? String, "127.0.0.1")
    let rules = try XCTUnwrap((parsed["routing"] as? JSON)?["rules"] as? [JSON])
    XCTAssertEqual(rules[0]["outboundTag"] as? String, next.route)
    XCTAssertEqual(rules[0]["domain"] as? [String], ["full:api64.ipify.org"])
    XCTAssertEqual(rules[1]["outboundTag"] as? String, "block")
    XCTAssertThrowsError(
      try supervisor.mobileSwitch(next, deadline: .distantPast, authorized: { true }) { _ in
        XCTFail("expired request ran")
      })
    var count = 0
    XCTAssertThrowsError(
      try supervisor.mobileSwitch(
        next, deadline: Date().addingTimeInterval(30), authorized: { true }
      ) { _ in
        count += 1
        if count == 2 { throw POSIXError(.ETIMEDOUT) }
      })
    XCTAssertEqual(count, 2)
    XCTAssertEqual(try store.load(), g)
    XCTAssertEqual(store.state?.route, g.route)
    XCTAssertTrue(store.state?.running == true)
    _ = try supervisor.mobileSwitch(
      next, deadline: Date().addingTimeInterval(30), authorized: { true }
    ) { _ in }
    XCTAssertEqual(try store.load(), next)
    try admin.update {
      $0.job = job
      $0.job?.target = try next.mobileVersion()
      $0.result = "pending"
    }
    _ = MobileController(store: store)
    XCTAssertEqual(try admin.read().result, "ok")
    XCTAssertEqual(
      api.handle(
        "POST", "/switch", headers,
        try JSONEncoder().encode(MobileJob(id: UUID(), version: job.version, mode: "*"))
      ).0, 409)
    try admin.revoke(XCTUnwrap(admin.snapshot().devices.first?.id))
    XCTAssertEqual(api.handle("GET", "/status", headers, Data()).0, 401)
    try admin.configure(nil)
    XCTAssertEqual(api.handle("GET", "/", [:], Data()).0, 403)
  }
}
