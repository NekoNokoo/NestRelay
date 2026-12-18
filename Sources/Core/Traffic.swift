import Foundation
import SQLite3

struct TrafficBytes: Equatable {
  var up: Int64 = 0
  var down: Int64 = 0
  var sum: Int64 { up + down }

  static func + (lhs: Self, rhs: Self) -> Self {
    Self(up: lhs.up + rhs.up, down: lhs.down + rhs.down)
  }
}

struct TrafficSnapshot {
  var total = TrafficBytes()
  var speed = TrafficBytes()
  var clients: [UUID: TrafficBytes] = [:]
  var nodes: [UUID: TrafficBytes] = [:]
  var lastSeen: [UUID: Date] = [:]
  var points: [(date: Date, bytes: TrafficBytes)] = []
}

private enum TrafficError: Error {
  case invalidResponse, queryFailed, storage
}

private struct TrafficSource: Hashable {
  let id: UUID
  let node: Bool

  init?(_ type: String, _ key: String) {
    switch type {
    case "user" where key.hasSuffix("@relay"):
      guard let uuid = UUID(uuidString: String(key.dropLast(6))) else { return nil }
      id = uuid
      node = false
    case "outbound":
      guard let uuid = UUID(uuidString: key) else { return nil }
      id = uuid
      node = true
    default: return nil
    }
  }
}

/// One instance per Xray child. Counters remain cumulative in Xray so a
/// failed SQLite transaction or missed poll can be recovered on the next tick.
final class TrafficPoller {
  private let store: TrafficStore
  private let engine: URL
  private var previous: [TrafficSource: TrafficBytes] = [:]
  private var last: Date?
  private var lastWrite: Date?
  private var moving = false

  init(root: URL, engine: URL) {
    store = TrafficStore(root: root)
    self.engine = engine
  }

  func poll() throws {
    let process = Process()
    process.executableURL = engine
    let socket = store.root.appendingPathComponent("stats.sock")
    process.arguments = ["api", "statsquery", "-s", "unix://" + socket.path, "-t", "1"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = try pipe.fileHandleForReading.readToEnd()
    process.waitUntilExit()
    guard process.terminationStatus == 0, let data else { throw TrafficError.queryFailed }
    try record(data, at: Date())
  }

  // Xray's protobuf JSON omits zeros and may encode int64 as strings.
  private struct Response: Decodable {
    let stat: [Counter]
    struct Counter: Decodable {
      let name: String
      let value: Int64
      enum Keys: CodingKey { case name, value }
      init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        name = try container.decode(String.self, forKey: .name)
        if let string = try? container.decode(String.self, forKey: .value) {
          guard let number = Int64(string) else { throw TrafficError.invalidResponse }
          value = number
        } else {
          value = try container.decodeIfPresent(Int64.self, forKey: .value) ?? 0
        }
        guard value >= 0 else { throw TrafficError.invalidResponse }
      }
    }
  }

  func record(_ data: Data, at now: Date) throws {
    var current = previous
    for counter in try JSONDecoder().decode(Response.self, from: data).stat {
      let parts = counter.name.components(separatedBy: ">>>")
      guard parts.count == 4, parts[2] == "traffic", let source = TrafficSource(parts[0], parts[1])
      else { continue }
      switch parts[3] {
      case "uplink": current[source, default: TrafficBytes()].up = counter.value
      case "downlink": current[source, default: TrafficBytes()].down = counter.value
      default: break
      }
    }
    var changes: [TrafficSource: TrafficBytes] = [:]
    var total = TrafficBytes()
    for (source, bytes) in current {
      let old = previous[source] ?? TrafficBytes()
      let delta = TrafficBytes(up: max(0, bytes.up - old.up), down: max(0, bytes.down - old.down))
      if delta == TrafficBytes() { continue }
      changes[source] = delta
      if !source.node { total = total + delta }
    }
    // Record the transition to idle, then avoid rewriting the database every tick.
    if !changes.isEmpty || moving || abs(now.timeIntervalSince(lastWrite ?? .distantPast)) >= 60 {
      var speed = TrafficBytes()
      if let last, now.timeIntervalSince(last) >= 0.5 {
        let seconds = now.timeIntervalSince(last)
        speed = TrafficBytes(
          up: Int64(Double(total.up) / seconds), down: Int64(Double(total.down) / seconds))
      }
      try store.append(changes, speed: speed, at: now)
      lastWrite = now
      moving = speed != TrafficBytes()
    }
    previous = current
    last = now
  }
}

struct TrafficStore {
  let root: URL
  private var file: URL { root.appendingPathComponent("traffic.sqlite") }
  private static let retention = 30 * 86400

  // Statements interpolate only Swift integers and canonical UUIDs.
  private func transaction(write: Bool, _ body: (OpaquePointer) throws -> Void) throws {
    var handle: OpaquePointer?
    // SQLite defaults to 0644. Create privately without changing the process umask.
    if write {
      let fd = open(file.path, O_CREAT | O_EXCL | O_CLOEXEC | O_WRONLY | O_NOFOLLOW, 0o600)
      if fd >= 0 { close(fd) } else if errno != EEXIST { throw TrafficError.storage }
    }
    let mode = write ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
    defer { sqlite3_close(handle) }
    guard sqlite3_open_v2(file.path, &handle, mode | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
      let db = handle
    else { throw TrafficError.storage }
    sqlite3_busy_timeout(db, 800)
    try run(db, write ? "BEGIN IMMEDIATE" : "BEGIN")
    if write {
      try run(
        db,
        """
        CREATE TABLE IF NOT EXISTS samples(
            minute INTEGER, node INTEGER, id TEXT, up INTEGER, down INTEGER, seen INTEGER,
            PRIMARY KEY(minute, node, id)
        ) WITHOUT ROWID
        """)
      try run(
        db,
        "CREATE TABLE IF NOT EXISTS live(id INTEGER PRIMARY KEY, time INTEGER, up INTEGER, down INTEGER)"
      )
    }
    try body(db)
    try run(db, "COMMIT")
  }

  private func run(_ db: OpaquePointer, _ sql: String, row: (OpaquePointer) -> Void = { _ in })
    throws
  {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw TrafficError.storage
    }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: row(statement)
      case SQLITE_DONE: return
      default: throw TrafficError.storage
      }
    }
  }

  fileprivate func append(
    _ changes: [TrafficSource: TrafficBytes], speed: TrafficBytes, at now: Date
  ) throws {
    let time = Int(now.timeIntervalSince1970)
    let minute = time / 60 * 60
    try transaction(write: true) { db in
      try run(db, "DELETE FROM samples WHERE minute < \(minute - Self.retention)")
      for (source, bytes) in changes {
        try run(
          db,
          """
          INSERT INTO samples VALUES(\(minute), \(source.node ? 1 : 0), '\(source.id.uuidString)', \(bytes.up), \(bytes.down), \(time))
          ON CONFLICT DO UPDATE SET up=up+excluded.up, down=down+excluded.down, seen=excluded.seen
          """)
      }
      try run(db, "INSERT OR REPLACE INTO live VALUES(1, \(time), \(speed.up), \(speed.down))")
    }
  }

  func reset(client: UUID) throws {
    try transaction(write: true) { db in
      try run(db, "DELETE FROM samples WHERE node=0 AND id='\(client.uuidString)'")
    }
  }

  func snapshot(from start: Date? = nil, until end: Date = Date(), bucket: Int? = nil) throws
    -> TrafficSnapshot
  {
    var result = TrafficSnapshot()
    guard FileManager.default.fileExists(atPath: file.path) else { return result }
    let to = Int(end.timeIntervalSince1970)
    let from =
      max(Int((start ?? .distantPast).timeIntervalSince1970), to - Self.retention) / 60 * 60
    guard to >= from else { return result }
    let range = "minute BETWEEN \(from) AND \(to)"
    try transaction(write: false) { db in
      try run(
        db,
        "SELECT node,id,SUM(up),SUM(down),MAX(seen) FROM samples WHERE \(range) GROUP BY node,id"
      ) { row in
        guard let text = sqlite3_column_text(row, 1),
          let id = UUID(uuidString: String(cString: text))
        else { return }
        let bytes = TrafficBytes(
          up: sqlite3_column_int64(row, 2), down: sqlite3_column_int64(row, 3))
        if sqlite3_column_int(row, 0) == 1 {
          result.nodes[id] = bytes
        } else {
          result.clients[id] = bytes
          result.lastSeen[id] = Date(timeIntervalSince1970: sqlite3_column_double(row, 4))
          result.total = result.total + bytes
        }
      }
      try run(db, "SELECT up,down FROM live WHERE time BETWEEN \(to - 12) AND \(to)") { row in
        result.speed = TrafficBytes(
          up: sqlite3_column_int64(row, 0), down: sqlite3_column_int64(row, 1))
      }
      guard let bucket, bucket >= 60 else { return }
      result.points = stride(from: from, through: to, by: bucket).map {
        (Date(timeIntervalSince1970: Double($0)), TrafficBytes())
      }
      try run(
        db,
        """
        SELECT (minute-\(from))/\(bucket) AS slot, SUM(up), SUM(down)
        FROM samples WHERE node=0 AND \(range) GROUP BY slot
        """
      ) { row in
        let index = Int(sqlite3_column_int(row, 0))
        result.points[index].bytes = TrafficBytes(
          up: sqlite3_column_int64(row, 1), down: sqlite3_column_int64(row, 2))
      }
    }
    return result
  }
}
