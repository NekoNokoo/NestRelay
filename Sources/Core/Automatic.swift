import Foundation

extension Gateway {
  var autoCandidates: [Node] {
    nodes.filter { automatic == "*" || $0.host.lowercased() == automatic }
  }

  mutating func enableAuto(_ scope: String) {
    automatic = scope.lowercased()
    route = "block"
    backups = []
  }
}

struct AutoPicker: Codable, Equatable {
  private(set) var history: [String: [Int?]] = [:]
  private(set) var active = "block"
  private var challenger: String?
  private(set) var checked = Date.distantPast

  private func score(_ key: String) -> Double {
    let samples = history[key] ?? []
    let times = samples.compactMap { $0 }
    guard !times.isEmpty else { return .infinity }
    return Double(times.reduce(0, +)) / Double(times.count)
      + 2000 * Double(samples.count - times.count) / Double(samples.count)
  }

  mutating func choose(_ samples: [String: Int?]) -> String {
    checked = Date()
    for (key, value) in samples {
      history[key] = Array(((history[key] ?? []) + [value]).suffix(5))
    }
    let best = samples.keys.filter { samples[$0] ?? nil != nil }.sorted().min {
      score($0) < score($1)
    }
    if let best, active != "block", samples.keys.contains(active) {
      if samples[active] == .some(nil) {
        challenger = nil
        if history[active]?.dropLast().last ?? nil != nil { return active }
      } else if best == active || score(best) >= score(active) * 0.8 {
        challenger = nil
        return active
      } else if challenger != best {
        challenger = best
        return active
      }
    }
    challenger = nil
    active = best ?? "block"
    return active
  }

  func summary(_ tag: String) -> String? {
    guard let values = history[tag], !values.isEmpty else { return nil }
    let time =
      (values.last ?? nil).map { String($0) + tr(" мс", " ms") } ?? tr("Нет ответа", "No reply")
    return "HTTPS · " + time + " · " + String(values.compactMap { $0 }.count) + "/"
      + String(values.count) + tr(" успешно", " succeeded")
  }
}

// A round owns its results. Discarding the monitor on reconfiguration also
// discards late completions. Only the supervisor thread applies route changes.
final class AutoMonitor {
  private let queue = OperationQueue()
  private let lock = NSLock()
  private var samples: [String: Int?] = [:]
  private var next = Date.distantPast
  private var picker = AutoPicker()

  init() { queue.maxConcurrentOperationCount = 3 }
  deinit { queue.cancelAllOperations() }

  func tick(_ gateway: Gateway, service: Supervisor, engine: URL) {
    let nodes = gateway.autoCandidates
    guard !nodes.isEmpty else { return }
    if let results = lock.withLock({ samples.count == nodes.count ? samples : nil }) {
      lock.withLock { samples.removeAll() }
      let previous = picker
      var candidate = gateway
      candidate.route = picker.choose(results)
      if candidate.route != previous.active && !service.replace(with: candidate) {
        if candidate.route == "block" {
          // Supervisor stopped the engine. Recovery must reapply even the same exit.
          service.health = picker
        } else {
          picker = previous
        }
        next = Date().addingTimeInterval(5)
      } else {
        service.health = picker
        next = Date().addingTimeInterval(60)
      }
    }
    guard Date() >= next else { return }
    next = .distantFuture
    for node in nodes {
      let bridge = service.bridges[node.id]
      queue.addOperation { [weak self] in
        let start = DispatchTime.now().uptimeNanoseconds
        let ok = (try? ExitCheck.probe(node, engine: engine, existing: bridge)) != nil
        let ms = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        guard let self else { return }
        self.lock.withLock { self.samples[node.tag] = .some(ok ? ms : nil) }
      }
    }
  }
}
