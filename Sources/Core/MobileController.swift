import Foundation

// Only the supervisor thread can stage or commit a new route. The HTTPS queue
// writes typed intents, never Xray configuration or credentials.
final class MobileController {
  private let admin: MobileAdmin
  private var listener: MobileTransport?
  private var generation: UUID?
  private var retry = Date.distantPast
  private var publish = Date.distantPast
  private var processed: UUID?

  init(store: ServiceStore) {
    admin = MobileAdmin(store: store)
    // A staged route is intentionally never persisted. An interrupted switch
    // starts again on the last committed gateway, without replaying the intent.
    if (try? admin.read().job) != nil {
      let committed = try? store.load()?.mobileVersion()
      try? admin.update {
        $0.result = committed != nil && committed == $0.job?.target ? "ok" : "failed"
        $0.job = nil
      }
    }
  }

  func tick(_ service: Supervisor) {
    guard admin.exists, let record = try? admin.read(), let config = record.config else {
      listener?.stop()
      listener = nil
      generation = nil
      return
    }
    if generation != record.generation
      || (Date() >= retry && (listener == nil || listener?.status == "failed"))
    {
      listener?.stop()
      generation = record.generation
      let api = MobileAPI(admin: admin, generation: record.generation)
      listener = try? MobileTransport(config: config, handler: api.handle)
      retry = Date().addingTimeInterval(15)
      publish = .distantPast
    }
    if Date() >= publish {
      let line =
        record.generation.uuidString + " " + String(Date().timeIntervalSince1970) + " "
        + (listener?.status ?? "failed")
      try? ServiceStore.write(Data(line.utf8), to: admin.heartbeat)
      publish = Date().addingTimeInterval(3)
    }
    guard let job = record.job else { return }
    var success = false
    var ms: Int?
    if processed != job.id {
      processed = job.id
      do {
        try admin.store.withLock {
          guard let current = service.gateway, admin.store.state?.running == true,
            try admin.store.load() == current, let deadline = job.deadline
          else { throw POSIXError(.ESTALE) }
          let next = try current.mobileChange(job.mode, version: job.version)
          func authorized() -> Bool {
            guard let fresh = try? admin.read() else { return false }
            return fresh.job?.id == job.id && deadline > Date()
              && fresh.access.devices.contains { $0.id == job.owner && $0.alive }
          }
          guard authorized() else { throw POSIXError(.EPERM) }
          ms = try service.mobileSwitch(next, deadline: deadline, authorized: authorized)
          success = true
        }
      } catch { admin.store.log("Phone route change rejected") }
    }
    try? admin.update { state in
      guard state.job?.id == job.id else { return }
      state.job = nil
      state.result = success ? "ok" : "failed"
      if success {
        state.latency = ms
        state.checked = ms == nil ? nil : Date()
        state.route = job.mode
      }
    }
  }
}
