import Foundation

struct Selection {
  var current: String?
  private var streak = [String: Int]()
  mutating func choose(_ group: [String], live: Set<String>) -> String {
    var active = current ?? group.first ?? "block"
    for id in group {
      let last = streak[id, default: 0]
      streak[id] = live.contains(id) ? max(last, 0) + 1 : min(last, 0) - 1
    }
    if active != "block", streak[active, default: 0] <= -2 {
      active = group.first(where: live.contains) ?? "block"
    } else if let better = group.prefix(while: { $0 != active }).first(where: {
      streak[$0, default: 0] >= 3
    }) {
      active = better
    }
    current = active
    return active
  }
}

struct Failover {
  private var selection = Selection()
  private var next = Date.distantPast
  private var task: Task<Void, Never>?
  private let results = Results()
  private final class Results: @unchecked Sendable {
    let lock = NSLock()
    var ready: Set<String>?
    func finish(_ result: Set<String>) { lock.withLock { ready = result } }
    func take() -> Set<String>? {
      lock.withLock {
        defer { ready = nil }
        return ready
      }
    }
  }

  mutating func tick(_ gateway: Gateway, now: Date = Date(), store: ServiceStore = Control.store)
    -> Gateway?
  {
    let group = [gateway.route] + gateway.backups
    guard let primary = gateway.nodes.first(where: { $0.tag == gateway.route && !$0.isUDP }) else {
      return nil
    }
    var change: Gateway?
    if let live = results.take() {
      task = nil
      let previous = selection.current ?? primary.tag
      let active = selection.choose(group, live: live)
      if previous != active {
        store.log(active == "block" ? "TCP probes failed · blocked" : "TCP probes · route selected")
        var copy = gateway
        copy.route = active
        copy.backups = []
        change = copy
      }
    }
    if task == nil && now >= next {
      next = now.addingTimeInterval(TimeInterval(gateway.interval))
      task = Task.detached { [results] in
        let live = await withTaskGroup(of: String?.self) { tasks in
          for node in gateway.nodes where group.contains(node.tag) {
            tasks.addTask {
              await Diagnostics.latency(host: node.host, port: node.port) == nil ? nil : node.tag
            }
          }
          var ids = Set<String>()
          for await id in tasks { if let id { ids.insert(id) } }
          return ids
        }
        results.finish(live)
      }
    }
    return change
  }
}
