import XCTest

@testable import RelayCore

final class TrafficTests: XCTestCase {
  private let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
  private let client = UUID(), node = UUID()
  private let time = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUpWithError() throws {
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
  }

  private func response(_ up: Int, _ down: Int) -> Data {
    Data(
      """
      {"stat":[
        {"name":"user>>>\(client)@relay>>>traffic>>>uplink","value":"\(up)"},
        {"name":"user>>>\(client)@relay>>>traffic>>>downlink","value":\(down)},
        {"name":"outbound>>>\(node)>>>traffic>>>downlink","value":"\(down)"},
        {"name":"outbound>>>\(node)>>>traffic>>>uplink"},
        {"name":"outbound>>>direct>>>traffic>>>downlink","value":999},
        {"name":"user>>>\(UUID())@example.org>>>traffic>>>downlink","value":"999"}
      ]}
      """.utf8)
  }

  func testCumulativeSamplesAndSpeedExcludeOutboundDuplication() throws {
    let poller = TrafficPoller(root: root, engine: root)
    let store = TrafficStore(root: root)
    try poller.record(response(4, 20), at: time)
    try poller.record(response(12, 60), at: time + 4)
    let snapshot = try store.snapshot(until: time + 4)
    XCTAssertEqual(snapshot.total, TrafficBytes(up: 12, down: 60))
    XCTAssertEqual(snapshot.clients[client], snapshot.total)
    XCTAssertEqual(snapshot.nodes[node], TrafficBytes(up: 0, down: 60))
    XCTAssertEqual(snapshot.speed, TrafficBytes(up: 2, down: 10))
    XCTAssertEqual(snapshot.lastSeen[client], time + 4)
    XCTAssertEqual(try store.snapshot(until: time + 60).speed.sum, 0)
    try poller.record(response(12, 60), at: time + 61)
    XCTAssertEqual(try store.snapshot(until: time + 61).lastSeen[client], time + 4)
  }

  func testClientResetPreservesOtherCountersAndRestartDoesNotLoseFirstSample() throws {
    let poller = TrafficPoller(root: root, engine: root)
    let store = TrafficStore(root: root)
    try poller.record(response(4, 20), at: time)
    try store.reset(client: client)
    try poller.record(response(5, 21), at: time + 2)
    XCTAssertEqual(try store.snapshot(until: time + 2).total.sum, 2)
    try TrafficPoller(root: root, engine: root).record(response(11, 41), at: time + 3)
    let snapshot = try store.snapshot(until: time + 3)
    XCTAssertEqual(snapshot.total.sum, 54)
    XCTAssertEqual(snapshot.nodes[node]?.down, 62)
  }

  func testPeriodChartAndRetention() throws {
    let poller = TrafficPoller(root: root, engine: root)
    let store = TrafficStore(root: root)
    try poller.record(response(4, 20), at: time)
    try poller.record(response(5, 30), at: time + 120)
    let recent = try store.snapshot(from: time + 60, until: time + 180, bucket: 60)
    XCTAssertEqual(recent.points.map(\.bytes.sum), [0, 11, 0])
    XCTAssertEqual(recent.total.sum, 11)
    try poller.record(response(8, 60), at: time + 31 * 86400)
    XCTAssertEqual(try store.snapshot(until: time + 180).total.sum, 0)
  }

  func testInvalidSampleDoesNotAdvanceBaseline() throws {
    let poller = TrafficPoller(root: root, engine: root)
    try poller.record(response(4, 20), at: time)
    XCTAssertThrowsError(try poller.record(Data("error".utf8), at: time + 1))
    XCTAssertThrowsError(try poller.record(response(-1, 26), at: time + 2))
    try poller.record(response(6, 30), at: time + 3)
    XCTAssertEqual(try TrafficStore(root: root).snapshot(until: time + 3).total.sum, 36)
  }

  func testDatabaseIsPrivateAndReadersDoNotCreateFiles() throws {
    let file = root.appendingPathComponent("traffic.sqlite")
    XCTAssertEqual(try TrafficStore(root: root).snapshot().total.sum, 0)
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    try TrafficPoller(root: root, engine: root).record(response(1, 2), at: time)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
  }

  func testDatabaseFailurePreservesCountersForNextTick() throws {
    let file = root.appendingPathComponent("traffic.sqlite")
    let poller = TrafficPoller(root: root, engine: root)
    try FileManager.default.createSymbolicLink(
      at: file, withDestinationURL: root.appendingPathComponent("other"))
    XCTAssertThrowsError(try poller.record(response(100, 1), at: time))
    try FileManager.default.removeItem(at: file)
    try poller.record(response(110, 2), at: time + 3)
    XCTAssertEqual(try TrafficStore(root: root).snapshot(until: time + 3).total.sum, 112)
  }
}
